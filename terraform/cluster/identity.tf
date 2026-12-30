# Purpose: the cluster's own identity, built with nothing typed by hand: its OIDC configuration,
# the IAM identity provider that trusts it, and the eight operator roles.
# Common failure: building the roles under one prefix and giving the cluster another;
# OpenShift Cluster Manager then looks for roles that do not exist.

locals {
  operator_role_prefix = var.cluster_name

  # Role name after the prefix => the service accounts it trusts and its AWS managed policy.
  operator_roles = {
    "openshift-image-registry-installer-cloud-credentials" = {
      service_accounts = ["openshift-image-registry:cluster-image-registry-operator", "openshift-image-registry:registry"]
      policy_arn       = local.operator_policies.openshift_hcp_image_registry_installer_cloud_credentials_policy
    }
    "openshift-ingress-operator-cloud-credentials" = {
      service_accounts = ["openshift-ingress-operator:ingress-operator"]
      policy_arn       = local.operator_policies.openshift_hcp_ingress_operator_cloud_credentials_policy
    }
    "openshift-cluster-csi-drivers-ebs-cloud-credentials" = {
      service_accounts = ["openshift-cluster-csi-drivers:aws-ebs-csi-driver-operator", "openshift-cluster-csi-drivers:aws-ebs-csi-driver-controller-sa"]
      policy_arn       = local.operator_policies.openshift_hcp_cluster_csi_drivers_ebs_cloud_credentials_policy
    }
    "openshift-cloud-network-config-controller-cloud-credentials" = {
      service_accounts = ["openshift-cloud-network-config-controller:cloud-network-config-controller"]
      policy_arn       = local.operator_policies.openshift_hcp_cloud_network_config_controller_cloud_credentials_policy
    }
    "kube-system-kube-controller-manager" = {
      service_accounts = ["kube-system:kube-controller-manager"]
      policy_arn       = local.operator_policies.openshift_hcp_kube_controller_manager_credentials_policy
    }
    "kube-system-capa-controller-manager" = {
      service_accounts = ["kube-system:capa-controller-manager"]
      policy_arn       = local.operator_policies.openshift_hcp_capa_controller_manager_credentials_policy
    }
    "kube-system-control-plane-operator" = {
      service_accounts = ["kube-system:control-plane-operator"]
      policy_arn       = local.operator_policies.openshift_hcp_control_plane_operator_credentials_policy
    }
    "kube-system-kms-provider" = {
      service_accounts = ["kube-system:kms-provider"]
      policy_arn       = local.operator_policies.openshift_hcp_kms_provider_credentials_policy
    }
  }

  operator_policies = data.rhcs_hcp_policies.all.operator_role_policies
}

data "rhcs_hcp_policies" "all" {}

# Red Hat hosts the issuer documents and keeps the signing key.
resource "rhcs_rosa_oidc_config" "this" {
  managed = true
}

resource "aws_iam_openid_connect_provider" "cluster" {
  url             = "https://${rhcs_rosa_oidc_config.this.oidc_endpoint_url}"
  client_id_list  = ["openshift", "sts.amazonaws.com"]
  thumbprint_list = [rhcs_rosa_oidc_config.this.thumbprint]
}

data "aws_iam_policy_document" "operator_trust" {
  for_each = local.operator_roles

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.cluster.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${rhcs_rosa_oidc_config.this.oidc_endpoint_url}:sub"
      values   = [for sa in each.value.service_accounts : "system:serviceaccount:${sa}"]
    }
  }
}

# Red Hat reads these tags when it creates the cluster. Without them it refuses the roles, although
# their policies are right, and no plan shows it. Red Hat's own module and the rosa command set the same five.
resource "aws_iam_role" "operator" {
  for_each           = local.operator_roles
  name               = substr("${local.operator_role_prefix}-${each.key}", 0, 64)
  assume_role_policy = data.aws_iam_policy_document.operator_trust[each.key].json

  tags = {
    red-hat-managed       = "true"
    rosa_hcp_policies     = "true"
    rosa_managed_policies = "true"
    operator_namespace    = split(":", each.value.service_accounts[0])[0]
    operator_name         = trimprefix(each.key, "${split(":", each.value.service_accounts[0])[0]}-")
  }
}

resource "aws_iam_role_policy_attachment" "operator" {
  for_each   = local.operator_roles
  role       = aws_iam_role.operator[each.key].name
  policy_arn = each.value.policy_arn

  # A new role takes a few seconds to be readable everywhere, and the cluster is asked for right after this.
  # Keep at least 20 seconds: during an apply, Terraform saves its state only when something changes 20 seconds
  # or more after the first change. Without this wait, a create that is cut off leaves roles that no state knows.
  provisioner "local-exec" {
    command = "sleep 20"
  }
}
