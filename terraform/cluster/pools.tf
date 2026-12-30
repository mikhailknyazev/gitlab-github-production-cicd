# Purpose: adopt the pools the cluster was born with, so that their rollout and drain settings
# are in code from the first apply.
# Common failure: declaring an instance type or subnet that differs from the pool's own;
# adoption is then refused as a change to a fixed attribute.

locals {
  # One subnet gives one pool named "workers"; several give "workers-0", "workers-1", ...
  born_pools = {
    for i, subnet in var.private_subnet_ids :
    (length(var.private_subnet_ids) == 1 ? "workers" : "workers-${i}") => subnet
  }

  # True only when both inputs are set and the pools go to the acknowledged minor version.
  workers_acknowledge = try(startswith(var.worker_openshift_version, "${var.upgrade_acknowledgements_for}."), false)
}

# Red Hat decides which subnet each numbered pool gets, and it need not follow your list. So ask.
data "rhcs_hcp_machine_pool" "born" {
  for_each = local.born_pools
  cluster  = rhcs_cluster_rosa_hcp.this.id
  name     = each.key
}

resource "rhcs_hcp_machine_pool" "workers" {
  for_each = local.born_pools

  cluster = rhcs_cluster_rosa_hcp.this.id
  name    = each.key
  # A pool that does not exist reads as null; the fallback keeps a failed create removable.
  subnet_id   = coalesce(data.rhcs_hcp_machine_pool.born[each.key].subnet_id, each.value)
  auto_repair = true
  replicas    = var.workers_per_zone

  # Null leaves the pools at the version they have, but do not go back to null once a version was set:
  # after an acknowledged upgrade, every apply would then fail. The control plane goes first, in a change of its
  # own: scripts/plan-gate.jq refuses a plan that says otherwise.
  version = var.worker_openshift_version
  # Without a version, the provider would drop this value and Terraform would stop with an error.
  upgrade_acknowledgements_for = local.workers_acknowledge ? var.upgrade_acknowledgements_for : null

  autoscaling = {
    enabled = false
  }

  aws_node_pool = {
    instance_type           = var.worker_instance_type
    node_drain_grace_period = 30
  }

  management = {
    max_surge       = "1"
    max_unavailable = "0"
  }

  # The service removes these pools with the cluster; do not fight it at destroy.
  ignore_deletion_error = true

  # Fixed once adopted. Without this, every change to the cluster shows these pools as changed too.
  lifecycle {
    ignore_changes = [subnet_id]
  }
}
