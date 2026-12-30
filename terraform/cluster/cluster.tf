# Purpose: one ROSA HCP cluster, declared with the provider's own resource and nothing around it.
# Common failure: a pipeline that returns before the cluster is ready; the two wait flags make
# "apply finished" mean "the cluster and its workers exist".

locals {
  # One tag names the cluster on everything, so that a later job can ask AWS what is left of it.
  tags = merge(var.tags, { "cluster" = var.cluster_name })
}

data "aws_caller_identity" "current" {}

# The account-wide roles exist already; they are created once per account, by an administrator.
data "aws_iam_role" "account" {
  for_each = toset(["Installer", "Support", "Worker"])
  name     = "${var.account_role_prefix}-HCP-ROSA-${each.key}-Role"
}

resource "rhcs_cluster_rosa_hcp" "this" {
  name                   = var.cluster_name
  cloud_region           = var.region
  aws_account_id         = data.aws_caller_identity.current.account_id
  aws_billing_account_id = data.aws_caller_identity.current.account_id
  aws_subnet_ids         = concat(var.private_subnet_ids, var.public_subnet_ids)
  availability_zones     = var.availability_zones
  private                = var.private
  machine_cidr           = var.machine_cidr

  # Create-only: these two seed the pools the cluster is born with. pools.tf manages them afterwards.
  replicas             = length(var.private_subnet_ids) * var.workers_per_zone
  compute_machine_type = var.worker_instance_type

  # The way in for the bootstrap and verify jobs: an administrator with a password, or one outside
  # issuer whose tokens the cluster accepts. Nobody can change this later. See access.tf.
  create_admin_user               = var.sign_in == null
  external_auth_providers_enabled = var.sign_in == null ? null : true

  sts = {
    role_arn             = data.aws_iam_role.account["Installer"].arn
    support_role_arn     = data.aws_iam_role.account["Support"].arn
    instance_iam_roles   = { worker_role_arn = data.aws_iam_role.account["Worker"].arn }
    operator_role_prefix = local.operator_role_prefix
    oidc_config_id       = rhcs_rosa_oidc_config.this.id
  }

  properties = {
    rosa_creator_arn = var.creator_arn
  }

  version                      = var.openshift_version
  channel                      = var.channel
  upgrade_acknowledgements_for = var.upgrade_acknowledgements_for
  ec2_metadata_http_tokens     = "required"
  tags                         = local.tags
  delete_protection            = var.delete_protection

  # The job waits for the cluster and its first workers, up to an hour for each.
  wait_for_create_complete                = true
  wait_for_std_compute_nodes_complete     = true
  max_hcp_cluster_wait_timeout_in_minutes = 60
  max_machinepool_wait_timeout_in_minutes = 60
  destroy_timeout                         = 90

  depends_on = [aws_iam_role_policy_attachment.operator]
}
