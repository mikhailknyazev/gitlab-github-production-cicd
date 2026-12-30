#!/usr/bin/env bash
# Purpose: remove one cluster and everything this configuration created for it.
# Common failure: a destroy that stopped halfway and was reported as done.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh" "$@"
need terraform jq aws curl

# A typed sentence, not a checkbox: the person names the cluster they mean to remove.
[[ "${CONFIRM:-}" == "destroy $CLUSTER" ]] || die "set CONFIRM to exactly: destroy $CLUSTER"

red_hat_sign_in RED_HAT_DEPLOY_SECRET_ID
tf_init

# A destroy plan holds secrets in clear text, like any saved plan. It lives in a folder of this
# run only, which is removed when the script ends, however it ends.
umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The destroy is planned first, and that plan is the one applied. Planning reads every resource
# again, so the checks below see the cluster as it is now, not as the last apply left it.
tf plan -destroy -input=false -lock-timeout=5m -var-file="$VAR_FILE" -out="$work/destroy.tfplan"
facts="$(tf show -json "$work/destroy.tfplan" | jq -c '
  [.prior_state.values.root_module.resources[]? | select(.type == "rhcs_cluster_rosa_hcp")] as $cluster
  | {shown: ($cluster | length), protected: ($cluster | map(.values.delete_protection) | any),
     region: (.variables.region.value // "")}')"

# Terraform removes what depends on the cluster first: its machine pools and the secret with the
# administrator's sign-in. Red Hat would refuse a protected cluster only after those were gone.
# So delete protection is read here, and it is turned off by a reviewed change, never by this job.
[[ "$(jq -r .protected <<<"$facts")" != true ]] ||
  die "delete protection is on for $CLUSTER; set delete_protection = false in a reviewed change first"
region="$(jq -er '.region | strings | select(test("^[a-z]{2}(-[a-z]+)+-[0-9]+$"))' <<<"$facts")" ||
  die "the destroy plan does not name a valid AWS region; nothing was removed"

# The state says in which AWS account and region the cluster was made, and which two IDs Red Hat gave it. The IDs
# come from the resources themselves: after a create that failed, Terraform's outputs can be missing.
if ! account="$(aws sts get-caller-identity --query Account --output text --no-cli-pager)" ||
  [[ ! "$account" =~ ^[0-9]{12}$ ]]; then
  die "AWS did not report the calling account; nothing was removed"
fi
state="$(tf show -json | jq -c --arg account "$account" --arg region "$region" '
  [.values.root_module.resources[]? | select(.mode == "managed")] as $all
  | def id_of(type): [$all[] | select(.type == type) | .values.id // empty][0] // "";
  {cluster: id_of("rhcs_cluster_rosa_hcp"), oidc: id_of("rhcs_rosa_oidc_config"), held: ($all | length),
   elsewhere: ([$all[].values | [.aws_account_id, .cloud_region], ((.arn // "") | split(":") | [.[4], .[3]])]
     | map(select(any([.[0] // "", $account], [.[1] // "", $region]; .[0] != "" and .[0] != .[1])) | map(. // "") | join(" "))
     | unique | join(", "))}')"

# Both IDs are gone from the state after the destroy, so they are printed before it. With them, a person can
# ask Red Hat directly whether the cluster and its OIDC configuration are gone.
cluster_id="$(jq -r .cluster <<<"$state")"
oidc_id="$(jq -r .oidc <<<"$state")"
echo "Before destroy: cluster ID ${cluster_id:-none in state}, OIDC configuration ID ${oidc_id:-none in state}"

# If this run looks in another account or region, every question below gets an empty answer, and that would read
# as "it is gone".
elsewhere="$(jq -r .elsewhere <<<"$state")"
[[ -z "$elsewhere" ]] || die "the state of $CLUSTER names the AWS account or region $elsewhere, but this run is signed in to $account" \
  "and clusters/$CLUSTER/cluster.tfvars says $region. Nothing was removed. Sign in to the cluster's account, and put its region back into that file"

# in_aws <tag> <value>: the machines and endpoints that carry this tag. No answer from AWS is not "none".
in_aws() {
  local machines endpoints asked=(--region "$region" --output json --no-cli-pager --filters "Name=tag:$1,Values=$2")
  if ! machines="$(aws ec2 describe-instances "${asked[@]}" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].InstanceId')" ||
    ! endpoints="$(aws ec2 describe-vpc-endpoints "${asked[@]}" --query "VpcEndpoints[?State!='deleted'].VpcEndpointId")"; then
    die "AWS could not be asked whether $CLUSTER still runs; nothing was removed"
  fi
  jq -nre --arg machines "$machines" --arg endpoints "$endpoints" '
    [$machines, $endpoints] | map(fromjson)
    | if all(.[]; type == "array" and all(.[]; type == "string" and length > 0))
      then add | join(" ") else error("AWS did not return two resource lists") end' ||
    die "AWS did not return two resource lists; nothing was removed"
}

if [[ "$(jq .shown <<<"$facts")" -eq 0 ]]; then
  # Red Hat answers "not found" for a deleted cluster, and also for one that this service account may not see.
  # In both cases Terraform leaves the cluster out of this plan, and would remove the roles and the OIDC provider
  # that a running cluster needs. So AWS is asked whether machines or endpoints with the cluster's ID still exist.
  if [[ -n "$cluster_id" ]]; then
    running="$(in_aws api.openshift.com/id "$cluster_id")"
    [[ -z "$running" ]] || die "Red Hat does not show the cluster $cluster_id to this service account, but AWS still has parts of it: $running." \
      "Nothing was removed. Sign in with a service account of the cluster's own Red Hat organization; at a terminal, first unset" \
      "RHCS_CLIENT_ID, RHCS_CLIENT_SECRET, RHCS_TOKEN and RHCS_URL. If the cluster is really gone, see" \
      "\"When the destroy job ends red\" in docs/operations/removing-a-cluster.md"
  fi
  # Terraform writes a cluster into the state only when it is ready. If a create job was cut off before that, the
  # state holds the roles alone, or still an earlier cluster, and Red Hat goes on building one that needs these
  # roles. So Red Hat and AWS are also asked for the name. The same name in another AWS account does not count.
  # Just after the cut, neither may show the new cluster yet. So both are asked for ten minutes and once more after
  # them, and one answer is enough to stop. An empty state has nothing to lose, so there both are asked once.
  window="${CREATE_SETTLE_SECONDS:-600}" step="${WAIT_STEP_SECONDS:-30}" waited=0
  [[ "$window" =~ ^[1-9][0-9]{2,4}$ && "$window" -ge 600 ]] ||
    die "CREATE_SETTLE_SECONDS must be a whole number of seconds and at least 600; nothing was removed"
  [[ "$step" =~ ^[1-9][0-9]{0,2}$ ]] || step=30
  [[ "$(jq -r .held <<<"$state")" -gt 0 ]] || window=0
  ((window == 0)) || echo "Red Hat does not show the state's cluster, or the state holds none. For $window seconds, Red Hat and AWS are asked for" \
    "a cluster $CLUSTER whose create was cut off. Nothing is removed before that."
  while true; do
    listed="$(clusters_at_red_hat "$account")" ||
      die "Red Hat did not say whether it has a cluster $CLUSTER; nothing was removed"
    [[ -z "$listed" ]] || die "Red Hat has a cluster $CLUSTER, $listed, that the state does not hold. Nothing was removed, because the" \
      "cluster still needs its roles. If its create was cut off, see \"A create that was cut off\" in docs/operations/removing-a-cluster.md." \
      "If the state is lost, see \"Backup and rebuild\" in docs/operations/day2-and-production.md"
    running="$(in_aws cluster "$CLUSTER")"
    [[ -z "$running" ]] || die "Red Hat shows this service account no cluster $CLUSTER, but AWS has parts with the tag cluster=$CLUSTER: $running." \
      "Nothing was removed. See \"When the destroy job ends red\" in docs/operations/removing-a-cluster.md"
    ((waited < window)) || break
    sleep "$step"
    waited=$((waited + step))
  done
  [[ -z "$cluster_id" ]] ||
    echo "Red Hat does not show the cluster $cluster_id, and AWS has no machine and no endpoint of it: it is gone. What is left goes now."
fi

# A saved plan is refused if the state changed after it was made, so nothing unseen is removed.
tf apply -input=false -lock-timeout=5m "$work/destroy.tfplan"

# Proof 1 of 2: Terraform's own record is empty.
remaining="$(tf state list | wc -l | tr -d ' ')"
[[ "$remaining" -eq 0 ]] || die "$remaining resources are still in state for $CLUSTER"
echo "Destroyed $CLUSTER. Terraform state holds no resources."

# Proof 2 of 2: AWS is asked what is still left, in the cluster's own region. The service creates
# resources in your network that Terraform never had in state, so an empty state cannot speak for them.
"$ROOT/scripts/left-behind.sh" "$CLUSTER" "$region" "$cluster_id"

# Without the cluster ID, AWS was not asked for the service's own tag. An earlier destroy may have
# emptied the state and then stopped at a leftover, so this run must not end as a pass.
[[ -n "$cluster_id" ]] || die "the state named no cluster ID, so what the service itself created in your network" \
  "was not looked for. If an earlier destroy ran, take the cluster ID from its log and run:" \
  "scripts/left-behind.sh $CLUSTER $region <cluster-id>. If no cluster was ever created, nothing more is left"
