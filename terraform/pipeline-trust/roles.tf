# Purpose: what each role may do. The plan role reads, and saves plans. The deploy role also
# writes, and only to the clusters on the list. The access role, for bootstrap and verify, reads
# the cluster's sign-in and changes no AWS object; it is the one that a runner inside the cluster's
# network holds. No role can change itself, the other roles or the forge's identity provider.
# Every operator role is named in full, once for each pipeline role, and IAM allows the inline
# policies of one role 10,240 characters in total. This root checks the deploy aggregate before
# creating or updating the role. Split a group that exceeds the limit into smaller role sets.
# Common failure: an administrator policy on the deploy role "until it works". Red Hat's installer
# role builds the cluster inside your account. The pipeline's role needs far less.

data "aws_caller_identity" "current" {}

# The administrator stores the viewer and writer accounts separately before applying this root.
data "aws_secretsmanager_secret" "red_hat" {
  for_each = { plan = var.red_hat_plan_secret_name, deploy = var.red_hat_deploy_secret_name }
  name     = each.value
}

# Optional: the credential that the bootstrap job hands to Argo CD for a private repository.
data "aws_secretsmanager_secret" "gitops_repo" {
  count = var.gitops_repo_secret_name == null ? 0 : 1
  name  = var.gitops_repo_secret_name
}

locals {
  account = data.aws_caller_identity.current.account_id
  iam     = "arn:aws:iam::${local.account}"

  # One state object and one lock object for each cluster; the same key that scripts/lib.sh uses.
  state_keys    = [for n in var.cluster_names : "clusters/${n}/terraform.tfstate"]
  state_objects = [for k in local.state_keys : "arn:aws:s3:::${var.state_bucket}/${k}"]
  state_locks   = [for o in local.state_objects : "${o}.tflock"]

  # Role sets use separate plan prefixes, even if their list includes the same cluster.
  saved_plans = [for n in var.cluster_names : "arn:aws:s3:::${var.state_bucket}/plans/${var.name}/${n}/*"]

  # The eight operator roles of a cluster, by the exact name that terraform/cluster/identity.tf
  # gives them: the cluster's name, a hyphen and one of these endings, cut to the 64 characters
  # that IAM allows. A pattern such as "<name>-*" would also match the roles of a cluster called
  # "<name>-eu", and every other role whose name happens to begin in the same way.
  operator_role_endings = [
    "openshift-image-registry-installer-cloud-credentials",
    "openshift-ingress-operator-cloud-credentials",
    "openshift-cluster-csi-drivers-ebs-cloud-credentials",
    "openshift-cloud-network-config-controller-cloud-credentials",
    "kube-system-kube-controller-manager",
    "kube-system-capa-controller-manager",
    "kube-system-control-plane-operator",
    "kube-system-kms-provider",
  ]
  operator_roles = [
    for pair in setproduct(var.cluster_names, local.operator_role_endings) :
    "${local.iam}:role/${substr("${pair[0]}-${pair[1]}", 0, 64)}"
  ]

  # The eight AWS managed policies that those roles carry, one each, and no other policy. The
  # pattern "ROSA*" would also admit the policy of Red Hat's installer role, which may do far more.
  operator_policies = [
    for name in [
      "ROSAImageRegistryOperatorPolicy",
      "ROSAIngressOperatorPolicy",
      "ROSAAmazonEBSCSIDriverOperatorPolicy",
      "ROSACloudNetworkConfigOperatorPolicy",
      "ROSAKubeControllerPolicy",
      "ROSANodePoolManagementPolicy",
      "ROSAControlPlaneOperatorPolicy",
      "ROSAKMSProviderPolicy",
    ] : "arn:aws:iam::aws:policy/service-role/${name}"
  ]

  # What Terraform reads of a role before it plans a change to it.
  role_reads = ["iam:GetRole", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:ListRoleTags"]

  # One secret for each cluster.
  admin_secrets = [for n in var.cluster_names : "arn:aws:secretsmanager:${var.region}:${local.account}:secret:rosa/${n}/admin-??????"]
  account_roles = ["${local.iam}:role/${var.account_role_prefix}-HCP-ROSA-*"]

  own_roles     = [for role in keys(local.audiences) : "${local.iam}:role/${var.name}-${role}"]
  own_providers = [local.provider_arn]

  # Red Hat gives each cluster's OIDC configuration an address under one host. The deploy role may
  # create and manage identity providers for that host only, never the forge's or any other.
  cluster_providers = "${local.iam}:oidc-provider/${var.cluster_issuer_host}/*"

  # A session must outlive its job. Plan takes minutes. Apply and destroy wait for the cluster,
  # and bootstrap waits for Argo CD.
  session_seconds = { plan = 3600, deploy = 10800, access = 7200 }

  # IAM counts the aggregate of the four deploy inline policies without formatting whitespace.
  deploy_policy_chars = sum([
    for policy in [data.aws_iam_policy_document.read, data.aws_iam_policy_document.write, data.aws_iam_policy_document.deploy_reads, data.aws_iam_policy_document.never] :
    length(jsonencode(jsondecode(policy.json)))
  ])
}

resource "aws_iam_role" "this" {
  for_each           = local.audiences
  name               = "${var.name}-${each.key}"
  description        = "Cluster lifecycle pipeline, ${each.key} jobs. Changed only by an administrator."
  assume_role_policy = data.aws_iam_policy_document.trust[each.key].json

  max_session_duration = local.session_seconds[each.key]

  lifecycle {
    precondition {
      condition     = each.key != "deploy" || local.deploy_policy_chars <= 10240
      error_message = "The deploy role's inline policies exceed IAM's 10,240-character aggregate limit. Use fewer clusters in this role set."
    }
  }
}

# Plan and deploy: read state, take the state lock, read the Red Hat credential, read what exists.
data "aws_iam_policy_document" "read" {
  # S3 answers "not found" for a missing object only to a caller that may list the bucket. Any
  # other caller gets "access denied", and Terraform's first init for a new cluster asks for a
  # state object that does not exist yet. The bucket holds state and saved plans only, and a
  # listing shows their names, never their content.
  statement {
    sid       = "FindState"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${var.state_bucket}"]
  }

  statement {
    sid       = "ReadState"
    actions   = ["s3:GetObject"]
    resources = local.state_objects
  }

  # Terraform locks state by writing an object beside it, so even a plan writes this one object.
  statement {
    sid       = "LockState"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = local.state_locks
  }

  # The operator roles are read as well, by a statement of each role's own further down.
  statement {
    sid       = "ReadAccountRoles"
    actions   = local.role_reads
    resources = local.account_roles
  }

  statement {
    sid       = "ReadIdentityProviders"
    actions   = ["iam:GetOpenIDConnectProvider", "iam:ListOpenIDConnectProviderTags"]
    resources = ["${local.iam}:oidc-provider/*"]
  }
}

# The plan role only: save a plan, and read the operator roles. A plan holds secrets in clear
# text, so it is kept in the state bucket and not in the forge. Only this role can put a plan there.
data "aws_iam_policy_document" "plan_only" {
  statement {
    sid       = "ReadTheRedHatViewerCredential"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [data.aws_secretsmanager_secret.red_hat["plan"].arn]
  }

  # Terraform reads the administrator's password to compare it, and the state holds that password as well.
  statement {
    sid       = "DescribeAdministratorSecrets"
    actions   = ["secretsmanager:DescribeSecret", "secretsmanager:GetResourcePolicy"]
    resources = local.admin_secrets
  }

  # The certificate of a cluster with sign_in is in no state, and a plan job waits for nobody's approval. So this
  # role does not get it. terraform/cluster sets the tag when it creates the secret. No tag means a password.
  statement {
    sid       = "ReadAdministratorPasswords"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = local.admin_secrets

    condition {
      test     = "StringNotEquals"
      variable = "aws:ResourceTag/sign_in"
      values   = ["own-token"]
    }
  }

  statement {
    sid       = "SavePlans"
    actions   = ["s3:PutObject"]
    resources = local.saved_plans
  }

  statement {
    sid       = "ReadOperatorRoles"
    actions   = local.role_reads
    resources = local.operator_roles
  }
}

# The deploy role only: write state and manage the few AWS objects of the cluster root.
data "aws_iam_policy_document" "write" {
  statement {
    sid       = "WriteState"
    actions   = ["s3:PutObject"]
    resources = local.state_objects
  }

  # An apply fetches the one plan that a person named by its checksum, and removes it after use.
  statement {
    sid       = "FetchAndRemoveSavedPlans"
    actions   = ["s3:GetObject", "s3:DeleteObject"]
    resources = local.saved_plans
  }

  # The eight operator roles of each listed cluster, by exact name, and no other role.
  statement {
    sid = "ManageOperatorRoles"
    actions = concat(local.role_reads, [
      "iam:CreateRole", "iam:DeleteRole", "iam:TagRole", "iam:UntagRole",
      "iam:UpdateAssumeRolePolicy", "iam:ListInstanceProfilesForRole",
      "iam:AttachRolePolicy", "iam:DetachRolePolicy",
    ])
    resources = local.operator_roles
  }

  # The guard against a role that grows: attaching is refused for every policy except the eight
  # operator policies. It is a refusal, so no allow statement, present or future, can widen it.
  # This role creates the operator roles, so it also decides whom they trust. Whoever controls it
  # can therefore reach what these eight policies allow, and nothing beyond them.
  statement {
    sid       = "AttachNothingButTheOperatorPolicies"
    effect    = "Deny"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = ["${local.iam}:role/*"]

    condition {
      test     = "ArnNotEquals"
      variable = "iam:PolicyARN"
      values   = local.operator_policies
    }
  }

  # The address of a cluster's identity provider is given by Red Hat at create time, so it cannot
  # be named here in advance. Its host and the tag stand in for the name. A provider for Red Hat's
  # host can be created only with the tag "cluster" set to a listed name; terraform/cluster sets
  # that tag on everything it makes. Creating with tags is also judged as tagging, so the tag
  # action is allowed with the same condition on the request.
  statement {
    sid       = "CreateClusterIdentityProviders"
    actions   = ["iam:CreateOpenIDConnectProvider", "iam:TagOpenIDConnectProvider"]
    resources = [local.cluster_providers]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/cluster"
      values   = var.cluster_names
    }
  }

  # A provider can be changed or deleted only while it carries that tag.
  statement {
    sid = "ManageClusterIdentityProviders"
    actions = [
      "iam:DeleteOpenIDConnectProvider", "iam:UpdateOpenIDConnectProviderThumbprint",
      "iam:TagOpenIDConnectProvider", "iam:UntagOpenIDConnectProvider",
    ]
    resources = [local.cluster_providers]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/cluster"
      values   = var.cluster_names
    }
  }

  # Protect the cluster tag on providers tagged for clusters outside this role set. AWS can expose
  # the new provider's tag during create-time authorization, so a listed value must not trigger
  # this deny. Keep other providers tagged to their own cluster, or keep them in another account.
  statement {
    sid       = "NeverMoveAClusterTag"
    effect    = "Deny"
    actions   = ["iam:TagOpenIDConnectProvider", "iam:UntagOpenIDConnectProvider"]
    resources = ["${local.iam}:oidc-provider/*"]

    condition {
      test     = "Null"
      variable = "aws:ResourceTag/cluster"
      values   = ["false"]
    }
    condition {
      test     = "StringNotEquals"
      variable = "aws:ResourceTag/cluster"
      values   = var.cluster_names
    }
    condition {
      test     = "ForAnyValue:StringEqualsIgnoreCase"
      variable = "aws:TagKeys"
      values   = ["cluster"]
    }
  }

  # A request can set the cluster tag only to a listed value. Untag has no request tag value.
  statement {
    sid       = "NeverRemoveOrSetForeignClusterTag"
    effect    = "Deny"
    actions   = ["iam:TagOpenIDConnectProvider", "iam:UntagOpenIDConnectProvider"]
    resources = ["${local.iam}:oidc-provider/*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestTag/cluster"
      values   = var.cluster_names
    }
    condition {
      test     = "ForAnyValue:StringEqualsIgnoreCase"
      variable = "aws:TagKeys"
      values   = ["cluster"]
    }
  }

  statement {
    sid = "ManageAdministratorSecrets"
    actions = [
      "secretsmanager:CreateSecret", "secretsmanager:DeleteSecret", "secretsmanager:PutSecretValue",
      "secretsmanager:UpdateSecret", "secretsmanager:TagResource", "secretsmanager:UntagResource",
    ]
    resources = local.admin_secrets
  }
}

# The deploy role only: its Red Hat writer credential and the regional absence check.
data "aws_iam_policy_document" "deploy_reads" {
  statement {
    sid       = "ReadTheRedHatWriterCredential"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [data.aws_secretsmanager_secret.red_hat["deploy"].arn]
  }

  # Terraform compares the secret, and scripts/first-admin.sh looks for a certificate that is there already.
  statement {
    sid       = "ReadAdministratorSecrets"
    actions   = ["secretsmanager:DescribeSecret", "secretsmanager:GetResourcePolicy", "secretsmanager:GetSecretValue"]
    resources = local.admin_secrets
  }

  # After a destroy, the job asks AWS what still carries the cluster's tag. This action cannot be
  # limited to named resources, and it returns names and tags, never content.
  statement {
    sid       = "ReadWhatCarriesATag"
    actions   = ["tag:GetResources"]
    resources = ["*"]
  }

  # That list keeps the names of deleted resources for a long time. These reads tell whether a name on it still
  # exists. EC2's Describe actions cannot be limited to named resources either.
  statement {
    sid = "ReadWhetherItStillExists"
    actions = [
      "ec2:DescribeInstances", "ec2:DescribeNetworkInterfaces", "ec2:DescribeSecurityGroups", "ec2:DescribeSnapshots",
      "ec2:DescribeVolumes", "ec2:DescribeVpcEndpoints",
    ]
    resources = ["*"]
  }
}

# The access role only: what bootstrap and verify read. They may run on a runner inside the
# cluster's network, which outlives a hosted runner's single job, so this role writes nothing in
# AWS and never sees the Red Hat credential. It still opens the clusters: the administrator's
# sign-in is in their state and in their secrets.
data "aws_iam_policy_document" "access" {
  statement {
    sid       = "FindState"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${var.state_bucket}"]
  }

  # Verify reads Terraform's outputs, which needs the state and no lock.
  statement {
    sid       = "ReadState"
    actions   = ["s3:GetObject"]
    resources = local.state_objects
  }

  statement {
    sid       = "ReadAdministratorSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = local.admin_secrets
  }

  # The bootstrap job passes this one credential to Argo CD. Without the variable, no statement.
  dynamic "statement" {
    for_each = data.aws_secretsmanager_secret.gitops_repo
    content {
      sid       = "ReadTheRepositoryCredential"
      actions   = ["secretsmanager:GetSecretValue"]
      resources = [statement.value.arn]
    }
  }
}

# Every role: an explicit refusal that no allow statement, present or future, can override.
data "aws_iam_policy_document" "never" {
  statement {
    sid       = "NeverChangeThePipelineItself"
    effect    = "Deny"
    actions   = ["iam:*"]
    resources = concat(local.own_roles, local.own_providers)
  }
}

resource "aws_iam_role_policy" "read" {
  for_each = { for role, value in aws_iam_role.this : role => value if role != "access" }
  name     = "read"
  role     = each.value.name
  policy   = data.aws_iam_policy_document.read.json
}

resource "aws_iam_role_policy" "plan_only" {
  name   = "plan-only"
  role   = aws_iam_role.this["plan"].name
  policy = data.aws_iam_policy_document.plan_only.json
}

resource "aws_iam_role_policy" "write" {
  name   = "write"
  role   = aws_iam_role.this["deploy"].name
  policy = data.aws_iam_policy_document.write.json
}

resource "aws_iam_role_policy" "deploy_reads" {
  name   = "deploy-reads"
  role   = aws_iam_role.this["deploy"].name
  policy = data.aws_iam_policy_document.deploy_reads.json
}

resource "aws_iam_role_policy" "access" {
  name   = "access"
  role   = aws_iam_role.this["access"].name
  policy = data.aws_iam_policy_document.access.json
}

resource "aws_iam_role_policy" "never" {
  for_each = aws_iam_role.this
  name     = "never"
  role     = each.value.name
  policy   = data.aws_iam_policy_document.never.json
}
