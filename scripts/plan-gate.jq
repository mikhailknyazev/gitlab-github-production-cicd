# Purpose: read one saved plan as JSON and refuse it for reasons a busy reviewer can miss.
# Common failure: trusting the exit status of "terraform plan"; it is 0 for every case below.
#
# Input:  terraform show -json <plan file>
# Called: jq -r --argjson max_workers 6 --arg allowed_types "m7i.xlarge,m7i.2xlarge" -f plan-gate.jq
# Output: one "Refused: ..." line per finding, a "Look: ..." line for a change that is allowed and easy to
# overlook, then one "Plan: ..." summary line.
# It prints names, counts, instance types and version numbers, never any other value: the JSON form
# of a plan shows secrets in clear text.

# Attributes the provider refuses to change after create (RHCS provider 1.7.14).
# The plan shows such a change as an ordinary update; the apply then fails.
def fixed: {
  rhcs_cluster_rosa_hcp: [
    ["name"], ["cloud_region"], ["domain_prefix"], ["external_id"], ["aws_account_id"],
    ["aws_subnet_ids"], ["availability_zones"], ["private"], ["etcd_encryption"], ["fips"],
    ["kms_key_arn"], ["etcd_kms_key_arn"], ["machine_cidr"], ["service_cidr"], ["pod_cidr"],
    ["host_prefix"], ["no_cni"], ["base_dns_domain"], ["shared_vpc"],
    ["sts", "role_arn"], ["sts", "support_role_arn"], ["sts", "instance_iam_roles"],
    ["sts", "oidc_config_id"], ["sts", "operator_role_prefix"], ["sts", "trust_policy_external_id"],
    ["aws_additional_compute_security_group_ids"],
    ["autoscaling_enabled"], ["min_replicas"], ["max_replicas"], ["compute_machine_type"],
    ["ec2_metadata_http_tokens"], ["worker_disk_size"],
    ["create_admin_user"], ["admin_credentials"],
    ["external_auth_providers_enabled"], ["log_forwarders_at_cluster_creation"]
  ],
  rhcs_hcp_machine_pool: [
    ["cluster"], ["name"], ["subnet_id"],
    ["aws_node_pool", "instance_type"], ["aws_node_pool", "additional_security_group_ids"],
    ["aws_node_pool", "ec2_metadata_http_tokens"], ["aws_node_pool", "disk_size"],
    ["aws_node_pool", "image_type"], ["aws_node_pool", "use_spot_instances"],
    ["aws_node_pool", "max_spot_price"],
    ["aws_node_pool", "capacity_reservation_id"], ["aws_node_pool", "capacity_reservation_preference"]
  ]
};

# Types an ordinary plan must never delete or replace. Removing them is the destroy target's job.
def protected: [
  "rhcs_cluster_rosa_hcp", "rhcs_rosa_oidc_config", "aws_iam_openid_connect_provider", "aws_iam_role",
  "rhcs_external_auth_provider"
];

# Follow a path through a value; a missing step gives null.
def at($path): reduce $path[] as $key (.; if type == "object" then .[$key] else null end);

# Follow the same path through "after_unknown"; true anywhere on the way means "not known yet".
def unknown_at($path):
  reduce $path[] as $key (.; if . == true then true elif type == "object" then .[$key] else null end);

# Drop the parts of a value that the plan cannot know yet, so that they do not count as a change.
def known($unknown):
  if $unknown == true then null
  elif type == "object" and ($unknown | type) == "object" then
    with_entries(.key as $key | select($unknown[$key] != true) | .value |= known($unknown[$key]))
  else . end;

def fixed_changes: [
  .resource_changes[]?
  | select(fixed[.type] != null)
  | select(.change.actions == ["update"])
  | . as $rc
  | fixed[$rc.type][] as $path
  | (($rc.change.after_unknown // {}) | unknown_at($path)) as $unknown
  | select($unknown != true)
  | select((($rc.change.before // {}) | at($path) | known($unknown))
        != (($rc.change.after // {}) | at($path) | known($unknown)))
  | "\($rc.address): \($path | join(".")) is fixed at create and this plan changes it"
];

def protected_deletes: [
  .resource_changes[]?
  | select(.type as $type | protected | index($type))
  | select(.change.actions | index("delete"))
  | "\(.address): this plan would \(if (.change.actions | length) > 1 then "replace" else "delete" end) it"
];

# A worker pool goes in two reviewed changes: first to no workers, then out of the code. So the work has moved
# before the pool is gone, and a pool that a copied or merged file has lost does not take its workers with it.
def pools_with_workers: [
  .resource_changes[]?
  | select(.type == "rhcs_hcp_machine_pool" and .mode != "data" and (.change.actions | index("delete")))
  # The provider always writes "enabled", also for a pool of a fixed size. No word about it is no "off".
  | select((.change.before.replicas == 0 and .change.before.autoscaling.enabled == false) | not)
  | "\(.address): this plan would \(if (.change.actions | length) > 1 then "replace" else "delete" end) a worker pool that may still have workers; keep it in the code, or first set it to 0 workers without autoscaling in a change of its own"
];

# When a cluster is gone from Red Hat, the provider drops it from the state and leaves its pools there. The apply
# would make a new cluster, which costs, and only then stop: a pool cannot change its cluster.
def old_pools:
  ([ .resource_changes[]?
     | select(.type == "rhcs_hcp_machine_pool" and .mode != "data" and .change.actions == ["update"])
     | select(((.change.after_unknown // {}) | unknown_at(["cluster"])) == true or .change.before.cluster != .change.after.cluster)
   ] | length) as $old
  | [ .resource_changes[]?
      | select($old > 0 and .type == "rhcs_cluster_rosa_hcp" and .mode != "data" and .change.actions == ["create"])
      | "\(.address): this plan creates a cluster, but the state still holds machine pools of an older one (\($old)), so the apply would fail after the new cluster is made; if the older cluster is gone from Red Hat, run the destroy target first, it empties the state, then plan again" ];

# A pool without a version keeps its old acknowledgement in the provider, whatever the plan says. Terraform then
# stops with "Provider produced inconsistent result after apply", at every apply until the version is back.
def kept_acknowledgements: [
  .resource_changes[]?
  | select(.type == "rhcs_hcp_machine_pool" and .mode != "data" and .change.actions == ["update"])
  | select(((.change.after_unknown // {}) | unknown_at(["version"])) != true and (.change.after.version // "") == "")
  | select(.change.before.upgrade_acknowledgements_for != null)
  | select(.change.before.upgrade_acknowledgements_for != .change.after.upgrade_acknowledgements_for)
  | "\(.address): a pool without a version cannot give up its acknowledgement, so the apply would fail; keep worker_openshift_version in the cluster's file, or put it back; to take it out, first take out upgrade_acknowledgements_for alone and apply, then the version"
];

# Every pool the cluster would have after this plan, changed or not, also one inside a module.
def resources: .resources[]?, (.child_modules[]? | resources);
def pools: [(.planned_values.root_module // {}) | resources | select(.type == "rhcs_hcp_machine_pool" and .mode != "data") | .values];

# A value that is known only after the apply is missing in the list above, and a missing one would count as none.
def unknown_sizes: [
  .resource_changes[]?
  | select(.type == "rhcs_hcp_machine_pool" and .mode != "data" and .change.after != null)
  | (.change.after_unknown // {}) as $unknown
  | (.change.after.autoscaling.enabled == true) as $grows
  | select(($unknown | unknown_at(["autoscaling", "enabled"]) == true or unknown_at(["aws_node_pool", "instance_type"]) == true)
      or (if $grows then ($unknown | unknown_at(["autoscaling", "max_replicas"])) == true or .change.after.autoscaling.max_replicas == null
          else ($unknown | unknown_at(["replicas"])) == true end))
  | "\(.address): its workers or its instance type are not known before the apply, so nobody can check them"
];

def size_findings:
  ($allowed_types | split(",") | map(select(length > 0))) as $allowed
  | (pools | map(if .autoscaling.enabled == true then (.autoscaling.max_replicas // 0) else (.replicas // 0) end) | add // 0) as $workers
  | (pools | map(.aws_node_pool.instance_type) | unique | map(select(. != null and (. as $type | $allowed | index($type) | not)))) as $bad_types
  # In jq a text is greater than any number, so a limit given as text would never refuse.
  | (if ($max_workers | type) != "number" then ["the worker limit is not a number"]
     elif $workers > $max_workers
     then ["the plan allows \($workers) workers and the limit is \($max_workers)"] else [] end)
  + ($bad_types | map("instance type \(.) is not on the allowed list"));

# A sign-in value among the inputs would be stored in the plan file in clear text.
def secret_inputs: [
  (.variables // {}) | to_entries[]
  | select(.key | test("password|secret|token|credential"; "i"))
  | select(.value.value != null and .value.value != "" and .value.value != {} and .value.value != [])
  | "input \(.key) carries a sign-in value, so this plan must not be kept"
];

# A released version as three numbers, so that 4.9 comes before 4.19. Anything else gives null.
def numbers:
  if type == "string" and test("^[0-9]+[.][0-9]+[.][0-9]+$") then split(".") | map(tonumber) else null end;

# How many minor versions lie between two versions. Clusters go from 4.22 to 5.0, and 4.23 may still come between
# them. So 5.0 counts as two after 4.22, the stricter reading. For 4.24 and later, and for any other first number,
# the answer is null: nobody knows yet where they stand.
def minors: numbers
  | if . == null then null elif .[0] == 4 and .[1] <= 23 then .[1] elif .[0] == 5 then 24 + .[1] else null end;

# Versions of the control plane and the pools. Red Hat's rules: the control plane goes first and never together
# with a pool, no pool is newer than the control plane, and none is more than two minor versions older.
# A pool whose version is left out is held only against the last two rules, when the control plane is about to go up
# or when the plan does not say whether it is.
# What runs now is "current_version" as this plan has just read it. "version" is only what was asked for:
# the upgrade starts later, and one made with "rosa" does not show there.
def version_findings:
  ([.resource_changes[]? | select(.type == "rhcs_cluster_rosa_hcp" and .mode != "data") | .change] | first) as $cluster
  | ($cluster.before == null) as $new
  | $cluster.after.version as $asked
  # A new cluster has no version yet, so the one that it is created with counts.
  | (if $new then $asked else $cluster.before.current_version end) as $runs
  | (($asked | numbers) != null and ($runs | numbers) != null and ($asked | numbers) > ($runs | numbers)) as $moving
  | (if $moving then $asked else $runs end) as $highest
  # An existing control plane gets another version, and the plan does not name both as released versions.
  | ($cluster.before != null and ((($cluster.after_unknown // {}) | unknown_at(["version"])) == true or $asked != $cluster.before.version)
      and (($asked | numbers) == null or ($runs | numbers) == null)) as $unclear
  | [ .resource_changes[]?
      | select(.type == "rhcs_hcp_machine_pool" and .mode != "data" and .change.after != null)
      | ((.change.after_unknown // {}) | unknown_at(["version"])) as $unknown
      | .change.after.version as $wanted
      # Red Hat makes the default pools together with the cluster, at its version. Any other new pool has none.
      | (.change.before == null and $new and ((.change.after.name // "") | test("^workers?(-[0-9]+)?$"))) as $born
      | (if $born then $runs else .change.before.current_version end) as $has
      | (if $unknown != true and ($wanted == null or $wanted == "") then
           (if .change.before == null then empty
            elif $unclear
            then "the plan does not say from which released version to which the control plane goes, so nobody can check that this pool may stay behind"
            elif $moving and ($has | numbers) == null
            then "the plan does not say which released version it runs, so nobody can check that it may stay behind the control plane's \($asked)"
            elif $moving and ($has | numbers) > ($asked | numbers)
            then "it runs \($has), which is newer than the control plane's \($asked); no pool may be newer than its control plane"
            elif $moving and (($has | minors) == null or ($asked | minors) == null)
            then "it runs \($has), and the control plane goes to \($asked), so the gate cannot count the versions between them"
            elif $moving and ($asked | minors) - ($has | minors) > 2
            then "it runs \($has), and the control plane's \($asked) would be \(($asked | minors) - ($has | minors)) minor versions ahead; the limit is two, so upgrade the pools first"
            else empty end)
         elif $unknown == true then "its version is not known before the apply, so nobody can check it"
         elif ($wanted | numbers) == null then "its version is not three numbers, such as 4.22.9"
         elif (($cluster.after_unknown // {}) | unknown_at(["version"])) == true
         then "the control plane's version is not known before the apply, so the pool's cannot be checked"
         elif ($runs | numbers) == null
         then "the plan does not say which released version the control plane runs, so the pool's cannot be checked"
         elif .change.before != null and ($has | numbers) == null
         then "the plan does not say which released version the pool runs, so the new one cannot be checked"
         elif $has != null and ($wanted | numbers) < ($has | numbers)
         then "version \($wanted) is lower than \($has), which the pool has; a pool cannot go back"
         elif $moving and $has != null and ($wanted | numbers) > ($has | numbers)
         then "the control plane is still to go from \($runs) to \($asked), so this pool cannot go to \($wanted) yet; upgrade the control plane alone, wait until it has ended, then upgrade the pools"
         elif ($wanted | numbers) > ($runs | numbers)
         then "version \($wanted) is higher than \($runs), which the control plane runs; upgrade the control plane first"
         elif ($wanted | minors) == null or ($highest | minors) == null
         then "the gate cannot count the versions between \($wanted) and the control plane's \($highest)"
         elif ($highest | minors) - ($wanted | minors) > 2
         then "version \($wanted) is \(($highest | minors) - ($wanted | minors)) minor versions behind the control plane's \($highest); the limit is two"
         else empty end) as $finding
      | "\(.address): \($finding)" ];

# Who may sign in to a running cluster is one small update in the plan. It can be right, for example when GitLab
# moves to a new address. With a wrong value nobody gets in any more, and neither does this pipeline's bootstrap.
def sign_in_changes: [
  .resource_changes[]?
  | select(.type == "rhcs_external_auth_provider" and .mode != "data" and .change.actions == ["update"])
  | . as $rc
  | [ ("issuer_url", "issuer_audiences", "issuer_ca", "claim_mapping_username_claim", "claim_mapping_groups_claim", "claim_validation_rule")
      | select(($rc.change.after_unknown // {})[.] == true or $rc.change.before[.] != $rc.change.after[.]) ]
  | select(length > 0)
  | "\($rc.address): this plan changes who may sign in to the running cluster (\(join(", "))); after a mistake here, only a temporary administrator from Red Hat gets in"
];

# An upgrade is a small update in the plan, too, and it is the one change that no later plan can take back.
def upgrades: [
  .resource_changes[]?
  | select((.type == "rhcs_cluster_rosa_hcp" or .type == "rhcs_hcp_machine_pool") and .mode != "data" and .change.actions == ["update"])
  | (.change.before.current_version // .change.before.version) as $runs
  | .change.after.version as $asked
  | select($asked != .change.before.version and ($asked | numbers) != null and ($runs | numbers) != null)
  | select(($asked | numbers) > ($runs | numbers))
  | "\(.address): this plan upgrades OpenShift from \($runs) to \($asked), and nobody can take that back"
];

# The pipeline's own name and the number of its temporary administrator stand in no resource, only in an output, so
# the plan's summary says "no changes" for them.
def name_changes:
  (.output_changes.sign_in // {}) as $change
  | [ ("pipeline_user", "first_admin")
      | select($change.actions == ["update"] and ($change.before | type) == "object" and ($change.after | type) == "object")
      | select($change.before[.] != $change.after[.]) ]
  | if index("pipeline_user") != null
    then "the pipeline gets another name on the running cluster; this apply takes a new temporary administrator, and the next bootstrap gives the new name the right and takes it from the old one"
    elif index("first_admin") != null
    then "this apply asks Red Hat for another temporary administrator of the running cluster"
    else empty end;

# Terraform's own rule for a program that reads this JSON: refuse a first number that you do not know. The names above
# could then stand elsewhere, and a list that is not found would read as "no changes". The same goes for a document
# without the list: a plan names every resource of the cluster, also those that stay as they are, and a state names none.
def unknown_form:
  if .format_version | type == "string" and test("^1[.][0-9]+$") | not then
    ["the plan's JSON has the form \(.format_version | tostring | .[0:20]), and this gate reads only 1.x"]
  elif .resource_changes | type == "array" and length > 0 | not then
    ["this JSON names no resource, so it is not the plan of a cluster"]
  else [] end;

def summary:
  [.resource_changes[]? | .change.actions | join("+") | select(. != "no-op" and . != "read")]
  | group_by(.) | map("\(.[0]) \(length)") | if length == 0 then "no changes" else join(", ") end;

(unknown_form + fixed_changes + protected_deletes + size_findings + secret_inputs + version_findings
 + old_pools + kept_acknowledgements + pools_with_workers + unknown_sizes) as $findings
| ($findings[] | "Refused: \(.)"), ((sign_in_changes[], name_changes, upgrades[]) | "Look: \(.)"), "Plan: \(summary)"
