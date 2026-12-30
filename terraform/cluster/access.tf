# Purpose: how the bootstrap and verify jobs sign in to the cluster.
# Without the input sign_in, the secret below holds the name and the password of the cluster's administrator.
# Terraform's state holds them too.
# With sign_in, there is no password. scripts/first-admin.sh stores a certificate in the secret that ends after
# a few hours. With it, the first bootstrap makes the job's own name an administrator. From then on, the jobs
# sign in with their ID token. The state holds neither the certificate nor the token.
# Who is administrator with sign_in: whoever reads the secret before the certificate ends, and every job on the
# protected branch as long as the cluster lives, because its token carries that name.
# Common failure: reading this secret from Terraform state or from a job log instead;
# both spread it to everyone who can read state or logs.

# The cluster accepts tokens of this issuer and of no other, so people and jobs share it. "sub" is
# the one claim that both kinds of token carry, and nobody can choose its value.
# No groups: the provider cannot put a prefix before their names, and Red Hat's own group
# "cluster-admins" is administrator on every cluster. Whoever may name a group at the issuer
# could then become administrator. Left out, the provider would take the claim "groups", so this
# names one that neither forge puts into a token.
resource "rhcs_external_auth_provider" "this" {
  count                        = var.sign_in == null ? 0 : 1
  cluster                      = rhcs_cluster_rosa_hcp.this.id
  name                         = "sign-in"
  issuer_url                   = var.sign_in.issuer
  issuer_ca                    = var.sign_in.issuer_ca
  issuer_audiences             = concat(["urn:rosa-cluster:${var.cluster_name}", local.console_client], var.sign_in.audiences)
  claim_mapping_username_claim = "sub"
  claim_mapping_groups_claim   = "no_groups"
  # The cluster refuses a token without these, before it asks what its holder may do.
  claim_validation_rule = [for claim, value in var.sign_in.required_claims : "${claim}:${value}"]
  console_client_id     = local.console_client
  console_client_secret = local.console_client
}

locals {
  # Without a client the web console does not start and reports a fault. By OpenShift's source, the installation then
  # never counts as complete, and the next minor version is refused. No issuer knows this client: the console runs, and
  # nobody can sign in there.
  console_client = "no-web-console"
}

resource "aws_secretsmanager_secret" "admin" {
  #checkov:skip=CKV_AWS_149:The AWS managed key encrypts it; the access role's policy decides who reads it, and a customer key would be one more policy to keep in step.
  #checkov:skip=CKV2_AWS_57:The cluster holds this password; rotating the copy here would not change it on the cluster. Move to an identity provider instead.
  name        = "rosa/${var.cluster_name}/admin"
  description = "Administrator of cluster ${var.cluster_name}. Read by the bootstrap and verify jobs only."

  # The plan role may not read a secret with this tag (terraform/pipeline-trust).
  tags = var.sign_in == null ? null : { sign_in = "own-token" }

  # Delete at once with the cluster, so that the same cluster name can be used again.
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "admin" {
  count     = var.sign_in == null ? 1 : 0
  secret_id = aws_secretsmanager_secret.admin.id
  secret_string = jsonencode({
    api_url  = rhcs_cluster_rosa_hcp.this.api_url
    username = rhcs_cluster_rosa_hcp.this.admin_credentials.username
    password = rhcs_cluster_rosa_hcp.this.admin_credentials.password
  })

  lifecycle {
    # The bootstrap job may write a newer version. A later plan must not put the first one back.
    ignore_changes = [secret_string]
    # A cluster that is made again gets a new password, so the copy follows it.
    replace_triggered_by = [rhcs_cluster_rosa_hcp.this.id]
  }
}
