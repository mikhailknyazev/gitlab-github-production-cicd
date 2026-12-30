#!/usr/bin/env bash
# Purpose: remove the whole setup of docs/setup/first-setup.md again, one part per call. Each part needs what the later parts
# remove, so keep this order:
#
#   scripts/remove-setup.sh pause       the runners, once no cluster stands
#   scripts/remove-setup.sh roles       the pipeline's three roles in AWS
#   scripts/remove-setup.sh alarm       the alarm for the AWS bill, if this setup made it
#   scripts/remove-setup.sh audiences   only if the setup used an identity provider that existed already
#   scripts/remove-setup.sh provider    only if the identity provider has a Terraform root of its own
#   scripts/remove-setup.sh bucket      the state bucket, for good
#   scripts/remove-setup.sh secrets     the two Red Hat accounts in AWS Secrets Manager
#   scripts/remove-setup.sh runners     the three runners in GitLab
#
# If another setup in this AWS account still has clusters, name each of them after pause, roles, bucket and secrets,
# together with the state bucket of that setup: scripts/remove-setup.sh pause <cluster>@<state bucket>
#
# It reads the names from ~/cluster-setup.env and GitLab's token from ~/.gitlab-header, and uses your own sign-in to AWS.
# Every part first makes sure that these names, this folder and the AWS account belong to one setup. Then it checks and
# removes in the same call, and names what it has checked. You can repeat each part.
# Common failure: a check on one thing and a removal of another, such as production's roles with test's names.
set +x
set -euo pipefail

stop() {
  echo "Stopped: $*" >&2
  exit 1
}
part="${1:-}"
[[ $# == 0 ]] || shift
case "$part" in
  pause | roles | alarm | audiences | provider | bucket | secrets | runners) ;;
  *) stop "give one part: pause, roles, alarm, audiences, provider, bucket, secrets or runners, in this order" ;;
esac
[[ $# == 0 || "$part" == pause || "$part" == roles || "$part" == bucket || "$part" == secrets ]] ||
  stop "only pause, roles, bucket and secrets take names of clusters"
others=" $* "
for word in "$@"; do
  [[ "$word" =~ ^[a-z0-9-]+@[a-z0-9.-]+$ ]] || stop "give a cluster of another setup as <cluster>@<state bucket of that setup>, not as $word"
done

cd "$(dirname "${BASH_SOURCE[0]}")/.."
[[ -r "$HOME/cluster-setup.env" ]] || stop "there is no ~/cluster-setup.env. The first step of docs/setup/first-setup.md writes it."
# shellcheck disable=SC1091  # The file is the reader's own.
source "$HOME/cluster-setup.env"
for tool in aws curl git jq terraform; do
  command -v "$tool" >/dev/null 2>&1 || stop "$tool is not installed"
done
# For jq 1.6, no answer at all is a success.
! jq -e . </dev/null >/dev/null 2>&1 || stop "this machine has $(jq --version), and this script needs jq 1.7 or newer"
path="${GITLAB_GROUP:?}/${GITLAB_PROJECT:?}"
scratch="$(mktemp -d)"
guarded=""
finish() {
  [[ -z "$guarded" ]] || cat "$scratch/main.tf" >"$guarded"
  rm -rf "$scratch"
}
trap finish EXIT

# ---- One setup: the names, the folder and the AWS account ----

# The file that the roles were made from says whose folder this is.
trust=terraform/pipeline-trust/trust.tfvars
[[ -r "$trust" ]] || stop "there is no $trust, so this folder has no setup. Go to the folder in which you made it."
in_folder() { sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"([^\"]*)\".*/\1/p" "$trust"; }
same() { # same <name in trust.tfvars> <value in ~/cluster-setup.env>
  local there
  there="$(in_folder "$1")"
  [[ "$there" == "$2" ]] ||
    stop "in $trust, $1 is \"$there\", and ~/cluster-setup.env has \"$2\". These are two setups. Nothing was changed."
}
same name "${ROLE_SET:?}"
same region "${AWS_REGION:?}"
same state_bucket "${STATE_BUCKET:?}"
same red_hat_plan_secret_name "${PLAN_SECRET:?}"
same red_hat_deploy_secret_name "${DEPLOY_SECRET:?}"
same host "${GITLAB_HOST:?}"
[[ "$(in_folder subject)" == "project_path:$path:"* ]] ||
  stop "$trust trusts \"$(in_folder subject)\", and ~/cluster-setup.env names the project $path. Nothing was changed."
own_clusters="$(sed -n '/^[[:space:]]*cluster_names/,/]/p' "$trust")"
for word in "$@"; do
  name="${word%@*}"
  [[ "$own_clusters" != *"\"$name\""* ]] ||
    stop "$name is a cluster of this setup ($trust), so it must go before the setup does. Nothing was changed."
done

# The address may begin with https:// or ssh://, and may name a port. A folder without an address has no project yet.
origin="$(git remote get-url origin 2>/dev/null)" || origin=""
[[ -z "$origin" ||
  "${origin%.git}" =~ ^((https|ssh)://([^/@]+@)?"$GITLAB_HOST"(:[0-9]+)?/|[^/@:]+@"$GITLAB_HOST":)"$path"$ ]] ||
  stop "this folder belongs to $origin, and ~/cluster-setup.env names $path on $GITLAB_HOST. Nothing was changed."
if [[ -z "$origin" && ("$part" == pause || "$part" == runners) ]]; then
  stop "this folder has no address of a GitLab project (git remote get-url origin). Nothing was changed."
fi

# The name of a bucket exists only once in the world, so the account that owns the state bucket is the setup's account.
account="" bucket_stands=true said=""
if [[ "$part" != runners ]]; then
  account="$(aws sts get-caller-identity --query Account --output text)" || stop "AWS did not say in which account you are"
  if ! said="$(aws s3api head-bucket --bucket "$STATE_BUCKET" --expected-bucket-owner "$account" 2>&1)"; then
    # The bucket goes before the secrets. Without it, the tag of each secret says to which setup it belongs.
    [[ "$part" == secrets && "$said" == *"(404)"* ]] ||
      stop "AWS does not show the state bucket $STATE_BUCKET as one of the account $account, in which you are: $said. Nothing was changed."
    bucket_stands=false
  fi
fi
# A cluster can be this setup's own although trust.tfvars no longer names it, for example after a create that failed. But
# the bucket keeps the state of every cluster that the setup has worked on, also when it is empty.
for word in "$@"; do
  [[ "$bucket_stands" == true ]] || break
  name="${word%@*}"
  held="$(aws s3api list-object-versions --bucket "$STATE_BUCKET" --expected-bucket-owner "$account" --prefix "clusters/$name/" \
    --query '[Versions[].Key, DeleteMarkers[].Key][]' --output json | jq length)" || held=""
  [[ "$held" == 0 ]] ||
    stop "this setup has worked on the cluster $name, because its bucket has a state for it, or AWS did not answer." \
      "Remove such a cluster first (docs/operations/removing-a-cluster.md). Nothing was changed."
done
echo "This setup: the roles $ROLE_SET, the bucket $STATE_BUCKET and the project $path on $GITLAB_HOST"

# ---- Questions. Each one fails if it got no clear answer. ----

api() {
  curl -q --fail-with-body --silent --show-error --connect-timeout 10 --max-time 30 --header "@$HOME/.gitlab-header" --header "Content-Type: application/json" \
    "https://$GITLAB_HOST/api/v4/$1" "${@:2}"
}
project="projects/$(jq -rn --arg path "$path" '$path | @uri')"

# Red Hat's list of the clusters in this AWS account, asked with the pipeline's own deploy account. So the answer comes
# from the organization in which the pipeline creates its clusters. If a create loses its state, its cluster is only here.
red_hat_lists() {
  local access
  access="$(aws secretsmanager get-secret-value --secret-id "$DEPLOY_SECRET" --query SecretString --output text |
    jq -er '"user = " + (.client_id + ":" + .client_secret | tojson)' |
    curl -q --config - --fail --silent --show-error --max-time 30 --retry 3 \
      --data grant_type=client_credentials --data scope=openid \
      https://sso.redhat.com/auth/realms/redhat-external/protocol/openid-connect/token | jq -er .access_token)" || return 1
  printf 'header = "Authorization: Bearer %s"\n' "$access" |
    curl -q --config - --fail --silent --show-error --max-time 30 --retry 3 --get --data size=500 \
      --data-urlencode "search=product.id = 'rosa' AND aws.sts.role_arn LIKE 'arn:%:$account:%'" \
      https://api.openshift.com/api/clusters_mgmt/v1/clusters |
    jq -er 'if (.items | type) != "array" or .total != (.items | length) then error("not the whole list") else .items end
      | map("\(.name) \(.id) \(.state // "unknown") \(.properties.rosa_creator_arn // "unknown")") | join("\n")'
}

their_state_holds() { # their_state_holds <bucket> <key> <type of a resource> <attributes that it must have, as JSON>
  aws s3api get-object --bucket "$1" --key "$2" --expected-bucket-owner "$account" "$scratch/theirs.json" >/dev/null &&
    jq -e --arg type "$3" --argjson wanted "$4" 'any(.resources[] | select(.mode == "managed" and .type == $type)
      | .instances[].attributes; . + $wanted == .)' "$scratch/theirs.json" >/dev/null
}
# Red Hat stores who created a cluster. For a cluster of a pipeline, that is its deploy role (creator_arn in its
# cluster.tfvars). Another name proves nothing, because this setup itself could have had other roles before. So the creator
# must still stand in AWS, and the state bucket of the other setup must hold both: this very role, by its own ID, and this
# very cluster. Then that setup can still remove the cluster when this one is gone. A role that somebody deleted and made
# again has a new ID, and under another path also a new ARN.
another_setup_keeps() { # another_setup_keeps <cluster> <ID> <creator>
  local word live bucket="" role="${3##*/}"
  for word in $others; do [[ "${word%@*}" != "$1" ]] || bucket="${word#*@}"; done
  [[ -n "$bucket" && "$bucket" != "$STATE_BUCKET" && "$role" != "$ROLE_SET-deploy" ]] &&
    live="$(aws iam get-role --role-name "$role" --query '{arn: Role.Arn, unique_id: Role.RoleId}' --output json)" &&
    jq -e --arg creator "$3" '.arn == $creator' <<<"$live" >/dev/null &&
    their_state_holds "$bucket" "admin/pipeline-trust/${role%-deploy}.tfstate" aws_iam_role "$live" &&
    their_state_holds "$bucket" "clusters/$1/terraform.tfstate" rhcs_cluster_rosa_hcp "$(jq -n --arg id "$2" '{$id}')"
}

# Each cluster in Red Hat's list stops the script, unless you named it and another setup looks after it.
red_hat_shows_none() {
  local listed name id state creator answer=0
  listed="$(red_hat_lists)" || {
    echo "Red Hat did not say which clusters stand. This question needs the deploy account in the secret $DEPLOY_SECRET."
    return 1
  }
  while read -r name id state creator; do
    [[ -n "$name" ]] || continue
    if another_setup_keeps "$name" "$id" "$creator"; then continue; fi
    echo "Red Hat lists the cluster $name with the ID $id. Its state is $state, and its creator is $creator"
    [[ "$others" != *" $name@"* ]] || echo "The bucket that you gave with $name does not prove that another setup looks after it"
    answer=1
  done <<<"$listed"
  return "$answer"
}

state_keys() {
  # shellcheck disable=SC2016 # JMESPath reads the backquotes.
  aws s3api list-objects-v2 --bucket "$STATE_BUCKET" --expected-bucket-owner "$account" "$@" \
    --query 'Contents[].Key || `[]`' --output json |
    jq -ser 'if length == 1 and (.[0] | type == "array" and all(.[]; type == "string" and length > 0))
      then .[0] | join("\n") else error("AWS did not return the object list") end'
}

# Every state below clusters/ must be readable and must hold nothing. Then Red Hat is asked.
no_cluster_stands() {
  local keys key count answer=0
  keys="$(state_keys --prefix clusters/)" || return 1
  while IFS= read -r key; do
    [[ "$key" == *.tfstate ]] || continue
    count="$(aws s3 cp "s3://$STATE_BUCKET/$key" - | jq '.resources | arrays | length')" || count=""
    echo "$key holds ${count:-an unknown number of} resources"
    [[ "$count" == 0 ]] || answer=1
  done <<<"$keys"
  red_hat_shows_none || answer=1
  return "$answer"
}
standing="a cluster still stands, or a state or Red Hat's list could not be read"

three='select(.description | IN("check", "lifecycle", "cluster-access"))'
# How many of the three runners are paused, by GitLab's own answer to each request.
paused_runners() {
  local id
  api "$project/runners?type=project_type" | jq ".[] | $three | .id" |
    while read -r id; do api "runners/$id" --request PUT --data '{"paused": true}'; done |
    jq -s 'map(select(.paused == true)) | length'
}
# How many runners could take a lifecycle job now, those of the group and of the whole server included?
ready_runners() {
  local tag
  for tag in lifecycle cluster-access; do api "$project/runners?paused=false&tag_list=$tag"; done |
    jq -s 'if length == 2 and all(type == "array") then add | length else "unknown" end'
}
# A cancelled job can still work on its last script. A job that waits would start with the next runner.
open_jobs() {
  local s="scope%5B%5D"
  api "$project/jobs?$s=running&$s=canceling&$s=pending&$s=waiting_for_resource" | jq 'arrays | length'
}
no_job_can_run() {
  [[ "$(ready_runners)" == 0 ]] ||
    stop "another runner can take the pipeline's jobs, or GitLab did not answer. See Settings > CI/CD > Runners."
  [[ "$(open_jobs)" == 0 ]] ||
    stop "a job still runs or waits, or GitLab did not answer. Cancel it in GitLab or let it end, then repeat this."
}

roles_that() { # roles_that <condition of the AWS CLI's --query>: the ARNs of the roles
  aws iam list-roles --query "Roles[?$1].Arn" --output text
}
trusting() { roles_that "contains(to_string(AssumeRolePolicyDocument), '$1')"; }
own_roles() { roles_that "RoleName=='$ROLE_SET-plan' || RoleName=='$ROLE_SET-deploy' || RoleName=='$ROLE_SET-access'"; }
none_left() { # none_left <what it means if one is left> <question...>
  local meaning="$1" found
  shift
  found="$("$@")" || stop "AWS did not say which roles there are. Nothing was removed."
  [[ -z "$found" ]] || stop "$meaning: ${found//[[:space:]]/ }. Nothing was removed."
}

# The one identity provider of this GitLab.
forge_provider() {
  aws iam list-open-id-connect-providers --output json \
    --query "OpenIDConnectProviderList[?ends_with(Arn, ':oidc-provider/$GITLAB_HOST')].Arn" |
    jq -er 'if length == 1 then .[0] else error("not one provider") end'
}

agree() { # agree <word> <what happens>
  local answer=""
  echo "$2"
  read -rp "Type $1 to go on: " answer || true
  [[ "$answer" == "$1" ]] || stop "you did not type $1. Nothing was removed."
}

# "prevent_destroy" protects the bucket and the provider from a mistake in a plan. Here somebody means it. When this
# script ends, the file is as it was.
lift_guard() {
  cat "$1" >"$scratch/main.tf" && guarded="$1"
  sed 's/prevent_destroy = true/prevent_destroy = false/' "$scratch/main.tf" >"$1"
}

# Terraform saves its plan of a removal, the script checks what this plan removes, and only this plan is carried out. If
# somebody changes the state in between, Terraform refuses the plan. If somebody has already deleted all of it by hand,
# the JSON of the plan has no "resource_changes", and carrying it out empties the state. This counts only if Terraform, which
# has just asked for everything in the state again, has found nothing.
plan_removal() { # plan_removal <folder> [<arguments of the plan>...]: what goes stands in $scratch/removal.json
  terraform -chdir="$1" plan -destroy -input=false -out="$scratch/removal.tfplan" "${@:2}" &&
    terraform -chdir="$1" show -json "$scratch/removal.tfplan" | jq -e '
      if (.format_version | tostring | startswith("1.") | not) or .complete != true or .errored != false then
        error("not a whole plan in a form that this script knows")
      elif has("resource_changes") then .resource_changes | (arrays // error("not a list of changes")) | map(select(.mode == "managed"))
        | if length > 0 and all(.change.actions == ["delete"]) then map({type} + .change.before) else error("not a removal") end
      elif [.prior_state | .. | objects | select(.mode == "managed")] == [] then []
      else error("the plan names nothing, but something is left") end' >"$scratch/removal.json" || return 1
  [[ "$(goes length)" != 0 ]] || echo "All of it is deleted already, so the next step only empties Terraform's state."
}
goes() { jq -r "$@" "$scratch/removal.json"; }
only_ours() { # only_ours <how jq knows a thing of this setup> [<arguments of jq>...]: nothing else may be in the plan
  local strange
  strange="$(goes "${@:2}" "map(select(($1) | not) | .type + \" \" + (.arn // .name // .id // \"without a name\")) | join(\", \")")" ||
    stop "the plan of the removal is not readable. Nothing was removed."
  [[ -z "$strange" ]] || stop "the plan would also remove what is not of this setup: $strange. Nothing was removed."
}
carry_out() { terraform -chdir="$1" apply "$scratch/removal.tfplan"; }

# ---- The parts ----

pause() {
  no_cluster_stands ||
    stop "$standing. Nothing was changed. If another setup looks after a cluster in Red Hat's list, give it as <cluster>@<state bucket of that setup>."
  [[ "$(paused_runners)" == 3 ]] || stop "GitLab did not pause all three runners. Remove no role yet."
  no_job_can_run
  # The last job may have created something after the first look, and Red Hat can list a new cluster a little later.
  echo "No job runs or can start. For ten minutes, the states and Red Hat are asked again for a cluster of the last job."
  for ((waited = 0; waited <= 600; waited += 60)); do
    no_cluster_stands ||
      stop "the last job has created something, or a state or Red Hat's list could not be read. Remove no role yet." \
        "A cluster that no state holds: see \"A create that was cut off\" in docs/operations/removing-a-cluster.md."
    ((waited == 600)) || sleep 60
  done
  echo "No state holds a cluster, Red Hat lists none of yours, and no job runs or can start. Go on with: $0 roles${*:+ $*}"
}

roles() {
  local state provider audiences
  tf() { terraform -chdir=terraform/pipeline-trust "$@"; }
  no_cluster_stands || stop "$standing. Nothing was removed."
  if [[ -n "$origin" ]]; then no_job_can_run; else echo "This folder has no project in GitLab yet, so no job can run."; fi
  tf init -input=false -reconfigure -lockfile=readonly \
    -backend-config="bucket=$STATE_BUCKET" -backend-config="region=$AWS_REGION" \
    -backend-config="key=admin/pipeline-trust/$ROLE_SET.tfstate" -backend-config="use_lockfile=true" ||
    stop "Terraform could not open the state of these roles. Nothing was removed."
  state="$(tf state pull)" || stop "the state of these roles cannot be read. Nothing was removed."
  if ! jq -e '.resources | arrays | length > 0' <<<"$state" >/dev/null; then
    none_left "Terraform's state holds nothing, but these roles stand" own_roles
    echo "The roles are gone already. Go on with: $0 alarm" && return
  fi
  plan_removal terraform/pipeline-trust -var-file=trust.tfvars || stop "Terraform could not plan the removal. Nothing was removed."
  # shellcheck disable=SC2016 # jq reads the dollars, not this shell
  only_ours 'def own: IN($set + ("-plan", "-deploy", "-access"));
    (.type == "aws_iam_role" and (.name | own) and (.arn | contains(":" + $account + ":")))
    or (.type == "aws_iam_role_policy" and (.role | own))
    or (.type == "aws_iam_openid_connect_provider" and (.arn | endswith(":iam::" + $account + ":oidc-provider/" + $host)))' \
    --arg set "$ROLE_SET" --arg account "$account" --arg host "$GITLAB_HOST"
  provider="$(goes '.[] | select(.type == "aws_iam_openid_connect_provider") | .arn')"
  if [[ -n "$provider" ]]; then
    audiences="$(aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$provider" --query ClientIDList --output json |
      jq -er --arg mine "urn:$ROLE_SET:" 'map(select(startswith($mine) | not)) | join(" ")')" ||
      stop "AWS did not say who signs in through the identity provider. Nothing was removed."
    [[ -z "$audiences" ]] ||
      stop "the identity provider would go too, and others sign in through it: $audiences." \
        "Move it first (docs/setup/several-accounts.md, \"If several sets of roles share the provider\"). Nothing was removed."
  fi
  agree "$ROLE_SET" "The plan above removes the roles of $ROLE_SET${provider:+ and the identity provider $provider}."
  carry_out terraform/pipeline-trust || stop "Terraform did not remove everything. Repeat this part."
  none_left "these roles still stand" own_roles
  echo "The roles are gone. Go on with: $0 alarm"
}

alarm() {
  local topic mails
  topic="$(jq -er '.resources[] | select(.type == "aws_sns_topic") | .instances[].attributes.arn' terraform/cost-guard/terraform.tfstate)" ||
    stop "terraform/cost-guard/terraform.tfstate names no alarm, so this folder did not make one or has removed it already." \
      "Leave an alarm that somebody else made. Nothing was removed."
  [[ "$topic" == *":$account:"* ]] || stop "this folder's alarm is in another AWS account: $topic. Nothing was removed."
  none_left "another setup still needs the alarm. Copy terraform/cost-guard/terraform.tfstate into its folder. Its roles" \
    trusting ":oidc-provider/$GITLAB_HOST"
  mails="$(aws sns list-subscriptions-by-topic --region us-east-1 --topic-arn "$topic" --query 'Subscriptions[].Endpoint' --output text)" ||
    stop "AWS did not say who gets the alarm's mail. Nothing was removed."
  # The limit has to be there, but its number does not matter here.
  terraform -chdir=terraform/cost-guard init -input=false -lockfile=readonly || stop "terraform init failed. Nothing was removed."
  plan_removal terraform/cost-guard -var="monthly_limit_usd=50" || stop "Terraform could not plan the removal. Nothing was removed."
  # shellcheck disable=SC2016 # jq reads the dollars, not this shell
  only_ours '.arn == $topic or .arn == ($topic | split(":") | .[2] = "cloudwatch" | .[5] = "alarm:" + .[5] | join(":"))' --arg topic "$topic"
  echo "The alarm watches the bill of the whole AWS account."
  agree "$ROLE_SET" "These people get its mail, so ask them before you go on: ${mails//[[:space:]]/ }"
  carry_out terraform/cost-guard || stop "the alarm still stands. Repeat this part."
  echo "The alarm is gone. Go on with: $0 audiences, $0 provider or $0 bucket (docs/setup/first-setup.md says which)"
}

audiences() {
  local provider role
  none_left "these roles still accept the jobs" trusting "urn:$ROLE_SET:"
  provider="$(forge_provider)" || stop "AWS does not show exactly one identity provider for $GITLAB_HOST. Nothing was removed."
  for role in plan deploy access; do
    aws iam remove-client-id-from-open-id-connect-provider --open-id-connect-provider-arn "$provider" --client-id "urn:$ROLE_SET:$role" ||
      stop "the audience urn:$ROLE_SET:$role is still there. Repeat this part."
  done
  echo "The provider no longer accepts the audiences of $ROLE_SET. What it accepts now:"
  aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$provider" --query ClientIDList --output text
}

provider() {
  local root=admin/forge-provider state arn
  [[ -f "$root/main.tf" ]] || stop "there is no $root/main.tf, so this folder does not hold the identity provider. Nothing was removed."
  state="$(terraform -chdir="$root" state pull)" ||
    stop "the state of $root cannot be read. Run its terraform init from the day when you made it. Nothing was removed."
  arn="$(jq -er '[.resources[] | select(.mode == "managed") | {type, arn: .instances[].attributes.arn}]
    | if length == 1 and .[0].type == "aws_iam_openid_connect_provider" then .[0].arn else error("more than the provider") end' <<<"$state")" ||
    stop "the state of $root does not hold exactly one identity provider. Nothing was removed."
  [[ "$arn" == arn:*:iam::"$account":oidc-provider/"$GITLAB_HOST" ]] ||
    stop "$root holds $arn, and that is not the provider for $GITLAB_HOST in the account $account. Nothing was removed."
  none_left "these roles still sign in through $arn" trusting "$arn"
  lift_guard "$root/main.tf"
  plan_removal "$root" || stop "Terraform could not plan the removal. Nothing was removed."
  # shellcheck disable=SC2016 # jq reads the dollars, not this shell
  only_ours '.arn == $arn' --arg arn "$arn"
  agree "$ROLE_SET" "Without $arn, no job of $GITLAB_HOST can sign in to this AWS account."
  carry_out "$root" || stop "the provider still stands. Repeat this part."
  echo "The identity provider $arn is gone. Go on with: $0 bucket"
}

stored_versions() { # what one call can delete, at most 1,000 versions
  # shellcheck disable=SC2016 # the AWS CLI reads the backquotes, not this shell
  aws s3api list-object-versions --bucket "$STATE_BUCKET" --expected-bucket-owner "$account" --output json \
    --query '{Objects: [Versions, DeleteMarkers][][] | [0:1000].{Key: Key, VersionId: VersionId}, Quiet: `true`}'
}

bucket() {
  local created keys key count answer
  created="$(jq -er '.resources[] | select(.type == "aws_s3_bucket") | .instances[].attributes.bucket' terraform/state-bucket/terraform.tfstate)" ||
    stop "terraform/state-bucket/terraform.tfstate names no bucket, so this folder did not make one. Let somebody who knows" \
      "your AWS account look at $STATE_BUCKET. Nothing was removed."
  [[ "$created" == "$STATE_BUCKET" ]] || stop "this folder made the bucket $created, not $STATE_BUCKET. Nothing was removed."
  none_left "these roles still use the bucket" own_roles
  # With the states goes the last trace of a cluster, so Red Hat is asked once more.
  no_cluster_stands ||
    stop "$standing. Nothing was removed. If the secret $DEPLOY_SECRET is deleted already, bring it back first:" \
      "aws secretsmanager restore-secret --secret-id $DEPLOY_SECRET"
  keys="$(state_keys)" ||
    stop "AWS did not say what the bucket holds. Nothing was removed."
  while IFS= read -r key; do
    case "$key" in
      *.tflock) stop "somebody works on a state now: $key. If nobody does, Terraform was cut off there. Nothing was removed." ;;
      *.tfstate) ;;
      *) continue ;;
    esac
    [[ "$(aws s3 cp "s3://$STATE_BUCKET/$key" - | jq '.resources | arrays | length')" == 0 ]] ||
      stop "$key still holds something, or cannot be read. Nothing was removed."
  done <<<"$keys"
  stored_versions >"$scratch/versions.json" || stop "AWS did not list the versions in the bucket. Nothing was removed."
  lift_guard terraform/state-bucket/main.tf
  terraform -chdir=terraform/state-bucket init -input=false -lockfile=readonly || stop "terraform init failed. Nothing was removed."
  plan_removal terraform/state-bucket -var="region=$AWS_REGION" -var="bucket_name=$STATE_BUCKET" ||
    stop "Terraform could not plan the removal. Nothing was removed."
  [[ "$(goes 'any(.type == "aws_s3_bucket")')" == true ]] ||
    stop "the plan does not name the bucket $STATE_BUCKET, but AWS has just shown it. Nothing was removed."
  # shellcheck disable=SC2016 # jq reads the dollars, not this shell
  only_ours '(.type | startswith("aws_s3_bucket")) and .bucket == $bucket' --arg bucket "$STATE_BUCKET"
  echo "Every state in the bucket is empty, and Red Hat lists no cluster of yours."
  agree "$STATE_BUCKET" "With the bucket goes the history of every state, for good. Copy first what your organization must keep."
  # A protected bucket does not lose versions by itself, so the list gets shorter with each round.
  while count="$(jq -ser '
    if length == 1 and (.[0].Objects | type == "array" and all(.[];
      (.Key | type == "string" and length > 0) and (.VersionId | type == "string" and length > 0)))
    then .[0].Objects | length else error("AWS did not return the version list") end' "$scratch/versions.json")" &&
    [[ "$count" != 0 ]]; do
    echo "Deleting $count stored versions"
    answer="$(aws s3api delete-objects --bucket "$STATE_BUCKET" --expected-bucket-owner "$account" \
      --delete "file://$scratch/versions.json" --output json)" || stop "AWS did not delete them. Repeat this part."
    [[ "$(jq -s 'map(.Errors[]?) | length' <<<"$answer")" == 0 ]] || stop "AWS kept some of them: $answer"
    stored_versions >"$scratch/versions.json" || stop "AWS did not list what is left. Repeat this part."
  done
  [[ "$count" == 0 ]] || stop "AWS did not say what is left. Repeat this part."
  carry_out terraform/state-bucket || stop "the bucket still stands. Repeat this part."
  echo "The bucket is gone. Go on with: $0 secrets"
}

# May this role read this secret? AWS works it out from every policy of the role. No answer counts as a yes. A
# permission with a condition can be missed, because AWS does not know here how the role would ask.
may_read() { # may_read <ARN of the role> <ARN of the secret>
  local answer
  answer="$(aws iam simulate-principal-policy --policy-source-arn "$1" --action-names secretsmanager:GetSecretValue \
    --resource-arns "$2" --query 'EvaluationResults[].EvalDecision' --output text)" || return 0
  [[ "$answer" != implicitDeny && "$answer" != explicitDeny ]]
}

secrets() {
  local name about owner arn role signed_in readers="" all standing_ones=()
  # The third one, Argo CD's credential, is there only if the roles may read it.
  all=("$PLAN_SECRET" "$DEPLOY_SECRET")
  name="$(in_folder gitops_repo_secret_name)"
  [[ -z "$name" ]] || all+=("$name")
  none_left "these roles still need the secrets" own_roles
  signed_in="$(trusting sts:AssumeRoleWithWebIdentity)" || stop "AWS did not say which roles there are. Nothing was removed."
  for name in "${all[@]}"; do
    about="$(aws secretsmanager describe-secret --secret-id "$name" --output json)" ||
      stop "AWS does not know the secret $name, or did not answer. Nothing was removed in this call."
    if [[ "$(jq -r 'has("DeletedDate")' <<<"$about")" == true ]]; then
      echo "The secret $name is deleted already."
      continue
    fi
    owner="$(jq -r '[.Tags[]? | select(.Key == "state-bucket") | .Value] | join(" ")' <<<"$about")"
    [[ "$owner" == "$STATE_BUCKET" ]] ||
      stop "the tag state-bucket of the secret $name is \"$owner\", not \"$STATE_BUCKET\", so another setup may have stored it." \
        "Leave it then. If only this setup uses it, give it this tag with \"aws secretsmanager tag-resource\". Nothing was removed."
    [[ "$(aws secretsmanager get-resource-policy --secret-id "$name" --output json |
      jq -r 'if .ARN then .ResourcePolicy // "none" else "unknown" end')" == none ]] ||
      stop "the secret $name has a policy of its own, so others may read it, or AWS did not answer. Nothing was removed."
    arn="$(jq -er .ARN <<<"$about")" || stop "AWS did not say which secret $name is. Nothing was removed."
    for role in $signed_in; do
      if may_read "$role" "$arn"; then readers+=" ${role##*/}"; fi
    done
    standing_ones+=("$name")
  done
  [[ -z "$readers" ]] || stop "these roles may read a secret, or AWS did not answer for them:$readers. Nothing was removed."
  # Without the deploy account nobody can ask any more whether a cluster stands.
  if [[ " ${standing_ones[*]:-} " == *" $DEPLOY_SECRET "* ]]; then
    if [[ "$bucket_stands" == true ]]; then no_cluster_stands; else red_hat_shows_none; fi || stop "$standing. Nothing was removed."
  fi
  if [[ "${#standing_ones[@]}" != 0 ]]; then
    agree "$ROLE_SET" "No role that a job can take reads ${standing_ones[*]}. AWS cannot say who else uses them."
    for name in "${standing_ones[@]}"; do
      aws secretsmanager delete-secret --secret-id "$name" --query DeletionDate --output text ||
        stop "the secret $name still stands. Repeat this part."
    done
  fi
  echo "The secrets are deleted. For 30 days, \"aws secretsmanager restore-secret --secret-id <name>\" brings one back." \
    "Go on with: $0 runners"
}

runners() {
  local ids id left
  ids="$(api "$project/runners?type=project_type" |
    jq -r "map($three) | if all(.paused) then .[].id else error(\"not paused\") end")" ||
    stop "one of the three runners is not paused, or GitLab did not answer. Begin with: $0 pause. Nothing was removed."
  for id in $ids; do api "runners/$id" --request DELETE || stop "the runner $id still stands. Repeat this part."; done
  left="$(api "$project/runners?type=project_type" | jq -er 'map("\(.id) \(.description)") | join(", ")')" || stop "GitLab did not say what is left."
  echo "The three runners are gone. Runners that others added to the project: ${left:-none}"
}

"$part" "$@"
