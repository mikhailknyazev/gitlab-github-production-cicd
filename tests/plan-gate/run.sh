#!/usr/bin/env bash
# Purpose: prove the plan gate on small plan documents, with no cloud and no credentials.
# A file named pass-*.json must give no "Refused:" line; a file named refuse-*.json must give at least one.
set -euo pipefail
cd "$(dirname "$0")"
failed=0
for plan in pass-*.json refuse-*.json; do
  result="$(jq -r --argjson max_workers 6 --arg allowed_types "m7i.xlarge,m7i.2xlarge" -f ../../scripts/plan-gate.jq "$plan")"
  refused="$(grep -c '^Refused: ' <<<"$result" || true)"
  case "$plan" in
    pass-*) [[ "$refused" -eq 0 ]] && verdict=ok || verdict=WRONG ;;
    refuse-*) [[ "$refused" -ge 1 ]] && verdict=ok || verdict=WRONG ;;
  esac
  printf '%-5s %s\n' "$verdict" "$plan"
  printf '%s\n' "$result" | sed 's/^/        /'
  [[ "$verdict" == ok ]] || failed=1
done
# A limit given as text. In jq any text is greater than any number, so the gate must refuse it itself.
result="$(jq -r --argjson max_workers '"6"' --arg allowed_types m7i.xlarge -f ../../scripts/plan-gate.jq pass-create.json)"
if grep -q '^Refused: the worker limit is not a number' <<<"$result"; then verdict=ok; else verdict=WRONG; failed=1; fi
printf '%-5s %s\n' "$verdict" "a worker limit given as text"
# Terraform gives its JSON another first number when an older reader can no longer trust what it finds.
for form in '"2.0"' '"10.1"' null 1.2 '""' '"1."' '"1.2 "' '"1.x"'; do
  result="$(jq --argjson form "$form" '.format_version = $form' pass-create.json |
    jq -r --argjson max_workers 6 --arg allowed_types m7i.xlarge -f ../../scripts/plan-gate.jq)"
  if [[ "$(grep -c '^Refused: ' <<<"$result")" == 1 ]] && grep -q "^Refused: the plan's JSON has the form .* reads only 1.x$" <<<"$result"; then verdict=ok; else verdict=WRONG; failed=1; fi
  printf '%-5s %s\n' "$verdict" "a plan whose JSON has the form $form"
done
# A document without the list of resources is no plan of a cluster. "terraform show -json" without a file gives the state.
for document in '{"format_version": "1.2"}' '{"format_version": "1.0", "terraform_version": "1.15.4", "values": {"root_module": {}}}' \
  '{"format_version": "1.2", "resource_changes": []}' '{"format_version": "1.2", "resource_changes": null, "output_changes": {}}' \
  '{"format_version": "1.2", "resource_changes": "none"}'; do
  result="$(jq -r --argjson max_workers 6 --arg allowed_types m7i.xlarge -f ../../scripts/plan-gate.jq <<<"$document" 2>/dev/null || true)"
  if [[ "$(grep -c '^Refused: ' <<<"$result")" == 1 ]] && grep -q '^Refused: this JSON names no resource' <<<"$result"; then verdict=ok; else verdict=WRONG; failed=1; fi
  printf '%-5s %s\n' "$verdict" "no list of resources: $document"
done
# One small plan for every rule. The list stands here a second time on purpose: whoever takes a rule out of
# plan-gate.jq must take it out here too, and a rule that is lost by accident turns the gate red.
rule() { # rule <type> <dotted path, or "delete">
  local want result
  want="$2 is fixed at create"
  [[ "$2" != delete ]] || want="this plan would delete it"
  result="$(jq -n --arg type "$1" --arg path "$2" '($path | split(".")) as $p
    | {format_version: "1.2", resource_changes: [{address: "planted", type: $type, change: (
        if $path == "delete" then {actions: ["delete"], before: {}, after: null}
        else {actions: ["update"], before: ({} | setpath($p; "a")), after: ({} | setpath($p; "b"))} end)}]}' |
    jq -r --argjson max_workers 6 --arg allowed_types m7i.xlarge -f ../../scripts/plan-gate.jq)"
  if ! grep -qF "Refused: planted: $want" <<<"$result"; then
    printf '%-5s %s\n' WRONG "the gate no longer refuses $1 $2"
    failed=1
  fi
}
for path in name cloud_region domain_prefix external_id aws_account_id aws_subnet_ids availability_zones private \
  etcd_encryption fips kms_key_arn etcd_kms_key_arn machine_cidr service_cidr pod_cidr host_prefix no_cni \
  base_dns_domain shared_vpc sts.role_arn sts.support_role_arn sts.instance_iam_roles sts.oidc_config_id \
  sts.operator_role_prefix sts.trust_policy_external_id aws_additional_compute_security_group_ids \
  autoscaling_enabled min_replicas max_replicas compute_machine_type ec2_metadata_http_tokens worker_disk_size \
  create_admin_user admin_credentials external_auth_providers_enabled log_forwarders_at_cluster_creation; do
  rule rhcs_cluster_rosa_hcp "$path"
done
for path in cluster name subnet_id aws_node_pool.instance_type aws_node_pool.additional_security_group_ids \
  aws_node_pool.ec2_metadata_http_tokens aws_node_pool.disk_size aws_node_pool.image_type \
  aws_node_pool.use_spot_instances aws_node_pool.max_spot_price aws_node_pool.capacity_reservation_id \
  aws_node_pool.capacity_reservation_preference; do
  rule rhcs_hcp_machine_pool "$path"
done
for type in rhcs_cluster_rosa_hcp rhcs_rosa_oidc_config aws_iam_openid_connect_provider aws_iam_role \
  rhcs_external_auth_provider; do
  rule "$type" delete
done
# The version of a pool. Each case is a small plan with a control plane and one pool, and the gate must give exactly
# the one refusal named here, or none. "-" means that it does not exist yet, "?" that the plan does not know the
# value, and "none" that there is no value. Both also carry an old "version" in the state, which nobody may trust.
versions() { # versions <case> <refusal, or "pass"> <control plane has> <control plane asked> <pool has> <pool asked> [<pool's name>]
  local result want="Refused: pool: $2"
  [[ "$2" != pass ]] || want=""
  result="$(jq -n --arg c_has "$3" --arg c_asked "$4" --arg p_has "$5" --arg p_asked "$6" --arg name "${7:-workers-0}" '
    def value: if . == "none" or . == "?" then null else . end;
    def change($has; $asked): {
      actions: [if $has == "-" then "create" else "update" end],
      before: (if $has == "-" then null else {name: $name, version: "4.1.1", current_version: ($has | value)} end),
      after: {name: $name, version: ($asked | value)},
      after_unknown: (if $asked == "?" then {version: true} else {} end)};
    {format_version: "1.2", resource_changes: [
      {address: "cluster", type: "rhcs_cluster_rosa_hcp", change: change($c_has; $c_asked)},
      {address: "born", mode: "data", type: "rhcs_hcp_machine_pool", change: change("-"; "?")},
      {address: "pool", mode: "managed", type: "rhcs_hcp_machine_pool", change: change($p_has; $p_asked)}]}' |
    jq -r --argjson max_workers 6 --arg allowed_types m7i.xlarge -f ../../scripts/plan-gate.jq | grep '^Refused: ' || true)"
  if [[ "$result" == "$want" ]]; then printf '%-5s %s\n' ok "pool version: $1"; else
    printf '%-5s %s\n        wanted: %s\n        got:    %s\n' WRONG "pool version: $1" "$want" "$result"
    failed=1
  fi
}
moving="the control plane is still to go from"
alone="upgrade the control plane alone, wait until it has ended, then upgrade the pools"
newer="which the control plane runs; upgrade the control plane first"
back="which the pool has; a pool cannot go back"
unchecked="so the pool's cannot be checked"
maystay="the plan does not say from which released version to which the control plane goes, so nobody can check that this pool may stay behind"
#        case                                                   answer  control plane    pool
versions "no input, and the control plane goes up"              pass    4.22.9 4.23.1    4.22.9 none
versions "no input, the control plane stays, and nobody knows what the pool runs" pass 4.1.1 4.1.1 none none
versions "no input, and nobody knows what the pool runs" \
  "the plan does not say which released version it runs, so nobody can check that it may stay behind the control plane's 4.23.1" 4.22.9 4.23.1 none none
versions "no input, and nobody knows what the control plane runs" "$maystay" none 4.23.1 4.22.9 none
versions "no input, and nobody knows where the control plane goes" "$maystay" 4.22.9 "?" 4.22.9 none
versions "no input, and a new pool beside a control plane that goes up" pass 4.22.9 4.23.1 - none gpu
versions "no input, and a pool stays two minor versions behind"  pass   4.22.9 4.23.1    4.21.7 none
versions "no input, and a pool would be three behind" \
  "it runs 4.20.3, and the control plane's 4.23.1 would be 3 minor versions ahead; the limit is two, so upgrade the pools first" 4.22.9 4.23.1 4.20.3 none
versions "no input, a pool is far behind and nothing goes up"   pass    4.23.1 4.23.1    4.20.3 none
versions "no input, and 5.0 comes after 4.22"                   pass    4.22.27 5.0.6    4.22.27 none
versions "no input, and a pool would be too old for 5.0" \
  "it runs 4.21.7, and the control plane's 5.0.6 would be 3 minor versions ahead; the limit is two, so upgrade the pools first" 4.22.27 5.0.6 4.21.7 none
versions "no input, and nobody knows where 4.24 stands beside 5.0" \
  "it runs 4.24.1, and the control plane goes to 5.1.2, so the gate cannot count the versions between them" 5.0.6 5.1.2 4.24.1 none
versions "no input, and the pool is newer than the control plane will be" \
  "it runs 5.1.2, which is newer than the control plane's 5.0.6; no pool may be newer than its control plane" 4.22.27 5.0.6 5.1.2 none
versions "no input, and a first number that the gate does not know" \
  "it runs 4.22.27, and the control plane goes to 6.0.1, so the gate cannot count the versions between them" 4.22.27 6.0.1 4.22.27 none
versions "the pools follow the control plane"                   pass    4.23.1 4.23.1    4.22.9 4.23.1
versions "the pools stop one patch below the control plane"     pass    4.23.2 4.23.2    4.22.9 4.23.1
versions "the pools take only a newer patch"                    pass    4.23.1 4.23.1    4.22.9 4.22.12
versions "the input is set to what the pool runs"               pass    4.22.9 4.22.9    4.22.9 4.22.9
versions "the control plane goes up and the pool stays"         pass    4.22.9 4.23.1    4.22.9 4.22.9
versions "the input is taken out again"                         pass    4.23.1 4.23.1    4.23.1 none
versions "both in one apply" \
  "$moving 4.22.9 to 4.23.1, so this pool cannot go to 4.23.1 yet; $alone"               4.22.9 4.23.1 4.22.9 4.23.1
versions "both in one apply, the pool to an older version than the control plane has" \
  "$moving 4.22.9 to 4.22.12, so this pool cannot go to 4.22.9 yet; $alone"              4.22.9 4.22.12 4.21.7 4.22.9
versions "higher than the control plane, one minor version" \
  "version 4.23.1 is higher than 4.22.9, $newer"                                         4.22.9 4.22.9 4.22.9 4.23.1
versions "higher than the control plane, the same minor version" \
  "version 4.22.12 is higher than 4.22.9, $newer"                                        4.22.9 4.22.9 4.22.9 4.22.12
versions "a file that asks the control plane for less than it runs"  pass                4.23.1 4.22.9 4.22.9 4.23.1
versions "two minor versions behind"                            pass    4.22.9 4.22.9    4.20.3 4.20.3
versions "three minor versions behind" \
  "version 4.19.8 is 3 minor versions behind the control plane's 4.22.9; the limit is two" 4.22.9 4.22.9 4.19.3 4.19.8
versions "the control plane would leave a pool three minor versions behind" \
  "version 4.20.3 is 3 minor versions behind the control plane's 4.23.1; the limit is two" 4.22.9 4.23.1 4.20.3 4.20.3
versions "a way back" "version 4.22.9 is lower than 4.22.12, $back"                      4.23.1 4.23.1 4.22.12 4.22.9
versions "a way back while the control plane goes up" \
  "version 4.22.9 is lower than 4.22.12, $back"                                          4.22.12 4.23.1 4.22.12 4.22.9
# The patch and minor numbers are numbers, not text: 9 comes before 10, and 4.9 before 4.19.
versions "4.20.9 to 4.20.10 is a way up"                        pass    4.20.10 4.20.10  4.20.9 4.20.10
versions "4.20.10 to 4.20.9 is a way back" "version 4.20.9 is lower than 4.20.10, $back" 4.20.10 4.20.10 4.20.10 4.20.9
versions "4.20.10 is higher than 4.20.9" "version 4.20.10 is higher than 4.20.9, $newer" 4.20.9 4.20.9 4.20.9 4.20.10
versions "4.9 is far behind 4.19" \
  "version 4.9.5 is 10 minor versions behind the control plane's 4.19.2; the limit is two" 4.19.2 4.19.2 4.9.5 4.9.5
versions "4.19 is higher than 4.9" "version 4.19.2 is higher than 4.9.5, $newer"         4.9.5 4.9.5 4.9.5 4.19.2
versions "the pools follow from 4.22 to 5.0"                    pass    5.0.6 5.0.6      4.22.27 5.0.6
versions "a pool of 4.22 is too old for 5.1" \
  "version 4.22.9 is 3 minor versions behind the control plane's 5.1.2; the limit is two" 5.1.2 5.1.2 4.22.9 4.22.9
versions "nobody knows how far 4.24 is from 5.1" \
  "the gate cannot count the versions between 4.24.1 and the control plane's 5.1.2"      5.1.2 5.1.2 4.24.1 4.24.1
# A new cluster comes with its default pools, at its own version. A pool that somebody adds has no version yet.
versions "a new cluster, the same version for both"             pass    - 4.22.9         - 4.22.9
versions "a new cluster, a higher version for its pools" \
  "version 4.23.1 is higher than 4.22.9, $newer"                                         - 4.22.9 - 4.23.1
versions "a new cluster, a lower version for its default pools" \
  "version 4.21.7 is lower than 4.22.9, $back"                                           - 4.22.9 - 4.21.7
versions "a new cluster, a lower version for an extra pool"     pass    - 4.22.9         - 4.21.7 gpu
versions "a new cluster whose version is not known" \
  "the control plane's version is not known before the apply, $unchecked"                - "?" - 4.22.9
versions "a new pool in an upgraded cluster, at its version"    pass    4.23.1 4.23.1    - 4.23.1 gpu
versions "a new pool in an upgraded cluster, an older version"  pass    4.23.1 4.23.1    - 4.21.7 gpu
versions "a new pool that is too old for the cluster" \
  "version 4.20.3 is 3 minor versions behind the control plane's 4.23.1; the limit is two" 4.23.1 4.23.1 - 4.20.3 gpu
versions "a new pool at a version that the control plane does not run yet" \
  "version 4.23.1 is higher than 4.22.9, $newer"                                         4.22.9 4.23.1 - 4.23.1 gpu
# Whatever the plan cannot say is refused, not passed.
versions "the pool's new version is not known" \
  "its version is not known before the apply, so nobody can check it"                    4.22.9 4.22.9 4.22.9 "?"
versions "the control plane's new version is not known" \
  "the control plane's version is not known before the apply, $unchecked"                4.22.9 "?" 4.22.9 4.22.9
versions "nobody knows what the control plane runs" \
  "the plan does not say which released version the control plane runs, $unchecked"      none 4.22.9 4.22.9 4.22.9
versions "nobody knows what the pool runs" \
  "the plan does not say which released version the pool runs, so the new one cannot be checked" 4.22.9 4.22.9 none 4.22.9
versions "a version of two numbers" "its version is not three numbers, such as 4.22.9"   4.22.9 4.22.9 4.21.7 4.22
versions "a version that is not a release" "its version is not three numbers, such as 4.22.9" 4.22.9 4.22.9 4.21.7 4.22.0-rc.1
# Two plans that Terraform makes and no apply can finish, and a worker pool that goes. Each case changes one of the
# test plans a little, and the gate must refuse it exactly so many times with these words, and for no other reason.
exact() { # exact <case> <number of refusals> <words in each> <test plan> [<change to every worker pool>]
  local result all right
  result="$(jq "(.resource_changes[] | select(.type == \"rhcs_hcp_machine_pool\") | .change) |= (${5:-.})" "$4" |
    jq -r --argjson max_workers 6 --arg allowed_types m7i.xlarge -f ../../scripts/plan-gate.jq)"
  all="$(grep -c '^Refused: ' <<<"$result" || true)"
  right="$(grep '^Refused: ' <<<"$result" | grep -cF "$3" || true)"
  if [[ "$all" -eq "$2" && "$right" -eq "$2" ]]; then printf '%-5s %s\n' ok "$1"; else
    printf '%-5s %s\n        wanted: %s times: %s\n%s\n' WRONG "$1" "$2" "$3" "$result"
    failed=1
  fi
}
old="the state still holds machine pools of an older one (3), so the apply would fail after the new cluster is made; if the older cluster is gone from Red Hat, run the destroy target first, it empties the state, then plan again"
kept="a pool without a version cannot give up its acknowledgement, so the apply would fail; keep worker_openshift_version in the cluster's file, or put it back; to take it out, first take out upgrade_acknowledgements_for alone and apply, then the version"
exact "a new cluster beside the pools of a lost one"    1 "$old"  refuse-create-beside-old-pools.json
exact "a new cluster beside pools of another cluster"   0 "$old"  refuse-create-beside-old-pools.json \
  '.after.cluster = .before.cluster | .after_unknown = {}'
exact "the pools' version and acknowledgement out"      3 "$kept" refuse-pool-version-and-acknowledgement-out.json
exact "the pools' version emptied instead"              3 "$kept" refuse-pool-version-and-acknowledgement-out.json '.after.version = ""'
# The failed apply has already taken the version out of the state, so the next plan shows only the acknowledgement.
exact "the plan after such an apply"                    3 "$kept" refuse-pool-version-and-acknowledgement-out.json '.before.version = null'
exact "the version out, the acknowledgement stays"      0 "$kept" refuse-pool-version-and-acknowledgement-out.json \
  '.after.upgrade_acknowledgements_for = .before.upgrade_acknowledgements_for'
gone="a worker pool that may still have workers; keep it in the code, or first set it to 0 workers without autoscaling in a change of its own"
left='if .actions == ["delete"] then'
exact "a worker pool goes with its workers"             1 "would delete $gone"  refuse-pool-with-workers-removed.json
exact "a worker pool is replaced"                       1 "would replace $gone" refuse-pool-with-workers-removed.json \
  "$left .actions = [\"delete\", \"create\"] | .after = .before else . end"
exact "a worker pool goes that may grow by itself"      1 "would delete $gone"  refuse-pool-with-workers-removed.json \
  "$left .before.replicas = 0 | .before.autoscaling = {enabled: true, min_replicas: 0, max_replicas: 3} else . end"
exact "a worker pool goes after its workers"            0 "would delete $gone"  refuse-pool-with-workers-removed.json \
  "$left .before.replicas = 0 else . end"
exact "a worker pool goes, and nobody says that it cannot grow" 1 "would delete $gone" refuse-pool-with-workers-removed.json \
  "$left .before.replicas = 0 | .before.autoscaling = null else . end"
exact "a worker pool goes, and it is not known whether it can grow" 1 "would delete $gone" refuse-pool-with-workers-removed.json \
  "$left .before.replicas = 0 | .before.autoscaling = {} else . end"
sizes="its workers or its instance type are not known before the apply, so nobody can check them"
exact "a number of workers that nobody knows"           1 "$sizes" pass-scale-inside-limit.json '.after_unknown.replicas = true'
exact "an instance type that nobody knows"              1 "$sizes" pass-scale-inside-limit.json '.after_unknown.aws_node_pool = {instance_type: true}'
exact "an autoscaling switch that nobody knows"         1 "$sizes" pass-scale-inside-limit.json '.after_unknown.autoscaling = {enabled: true}'
exact "autoscaling whose upper end nobody knows"        1 "$sizes" pass-scale-inside-limit.json \
  '.after.autoscaling = {enabled: true} | .after_unknown.autoscaling = {max_replicas: true}'
exact "autoscaling without a number of workers of its own" 0 "$sizes" pass-scale-inside-limit.json \
  '.after.autoscaling = {enabled: true, max_replicas: 3} | .after_unknown = {replicas: true, autoscaling: {}}'
# Who may sign in to a running cluster: allowed, but never silent, and without the values themselves.
look() { # look <case> <the fields that the gate must name, or "nothing"> <jq change of the plan>
  local result want=""
  [[ "$2" == nothing ]] || want="Look: sign-in: this plan changes who may sign in to the running cluster ($2); after a mistake here, only a temporary administrator from Red Hat gets in"
  result="$(jq -n '{issuer_url: "https://old.example.com", issuer_audiences: ["a"], claim_validation_rule: ["project_id:42"], console_client_id: null} as $was
    | {format_version: "1.2", resource_changes: [{address: "sign-in", mode: "managed", type: "rhcs_external_auth_provider",
        change: {actions: ["update"], before: $was, after: $was, after_unknown: {}}}]} | .resource_changes[0].change |= ('"$3"')' |
    jq -r --argjson max_workers 6 --arg allowed_types m7i.xlarge -f ../../scripts/plan-gate.jq | grep -v '^Plan: ' || true)"
  if [[ "$result" == "$want" ]]; then printf '%-5s %s\n' ok "$1"; else
    printf '%-5s %s\n        wanted: %s\n        got:    %s\n' WRONG "$1" "$want" "$result"
    failed=1
  fi
}
look "another issuer and another project" "issuer_url, claim_validation_rule" \
  '.after.issuer_url = "https://new.example.com" | .after.claim_validation_rule = ["project_id:43"]'
look "required claims that are gone"      claim_validation_rule '.after.claim_validation_rule = []'
look "an issuer that nobody knows yet"    issuer_url '.after.issuer_url = null | .after_unknown.issuer_url = true'
look "only the web console's client"      nothing '.after.console_client_id = "console"'
look "a new cluster's first issuer"       nothing '.actions = ["create"] | .before = null'
name_look() { # name_look <case> <how the gate's line begins, or "nothing"> <before> <after>: the output sign_in
  local result
  result="$(jq -n --argjson before "$3" --argjson after "$4" \
    '{format_version: "1.2", resource_changes: [{address: "it", mode: "managed", type: "terraform_data", change: {actions: ["no-op"], before: {}, after: {}}}], output_changes: {sign_in: {actions: (if $before == null then ["create"] elif $before == $after then ["no-op"] else ["update"] end), before: $before, after: $after}}}' |
    jq -r --argjson max_workers 6 --arg allowed_types m7i.xlarge -f ../../scripts/plan-gate.jq | grep -v '^Plan: ' || true)"
  if [[ "$2" == nothing && -z "$result" ]] || [[ "$2" != nothing && "$result" == "Look: $2"* && "$result" != *$'\n'* ]]; then printf '%-5s %s\n' ok "$1"; else
    printf '%-5s %s\n        wanted: %s\n        got:    %s\n' WRONG "$1" "$2" "$result"
    failed=1
  fi
}
name_look "another name for the pipeline"        "the pipeline gets another name" '{"pipeline_user":"i#a","first_admin":1}' '{"pipeline_user":"i#b","first_admin":2}'
name_look "one more temporary administrator"     "this apply asks Red Hat for another" '{"pipeline_user":"i#a","first_admin":1}' '{"pipeline_user":"i#a","first_admin":2}'
name_look "the pipeline's name on a new cluster" nothing null '{"pipeline_user":"i#a","first_admin":1}'
name_look "the pipeline's name as before"        nothing '{"pipeline_user":"i#a","first_admin":1}' '{"pipeline_user":"i#a","first_admin":1}'
name_look "a cluster with a password"            nothing null null
# An upgrade: allowed, but never silent, because nobody can take it back.
upgrade_look() { # upgrade_look <case> <the versions in the gate's line, or "nothing"> <resource type> <before> <after>
  local result want=""
  [[ "$2" == nothing ]] || want="Look: it: this plan upgrades OpenShift $2, and nobody can take that back"
  result="$(jq -n --arg type "$3" --argjson before "$4" --argjson after "$5" \
    '{format_version: "1.2", resource_changes: [{address: "it", mode: "managed", type: $type, change: {actions: (if $before == null then ["create"] else ["update"] end), before: $before, after: $after, after_unknown: {}}}]}' |
    jq -r --argjson max_workers 6 --arg allowed_types m7i.xlarge -f ../../scripts/plan-gate.jq | grep '^Look: ' || true)"
  if [[ "$result" == "$want" ]]; then printf '%-5s %s\n' ok "$1"; else
    printf '%-5s %s\n        wanted: %s\n        got:    %s\n' WRONG "$1" "$want" "$result"
    failed=1
  fi
}
upgrade_look "an upgrade of the control plane"      "from 4.21.47 to 4.22.27" rhcs_cluster_rosa_hcp '{"version":"4.21.47","current_version":"4.21.47"}' '{"version":"4.22.27"}'
upgrade_look "the same, when the plan names only what was asked for" "from 4.21.47 to 4.22.27" rhcs_cluster_rosa_hcp '{"version":"4.21.47"}' '{"version":"4.22.27"}'
upgrade_look "a pool's first upgrade"               "from 4.21.47 to 4.22.27" rhcs_hcp_machine_pool '{"version":null,"current_version":"4.21.47"}' '{"version":"4.22.27"}'
upgrade_look "a tag while an upgrade still runs"    nothing rhcs_cluster_rosa_hcp '{"version":"4.22.27","current_version":"4.21.47"}' '{"version":"4.22.27"}'
upgrade_look "a pool that names the version it has" nothing rhcs_hcp_machine_pool '{"version":null,"current_version":"4.22.27"}' '{"version":"4.22.27"}'
upgrade_look "a new cluster is no upgrade"          nothing rhcs_cluster_rosa_hcp null '{"version":"4.22.27"}'
# A pool inside a module counts like any other.
result="$(jq '.planned_values.root_module |= {child_modules: [{child_modules: [.]}]}' refuse-too-many-workers.json |
  jq -r --argjson max_workers 6 --arg allowed_types m7i.xlarge -f ../../scripts/plan-gate.jq)"
if grep -q '^Refused: the plan allows .* workers and the limit is 6' <<<"$result"; then verdict=ok; else verdict=WRONG; failed=1; fi
printf '%-5s %s\n' "$verdict" "too many workers in a pool inside a module"
exit "$failed"
