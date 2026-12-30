# Purpose: who may become each role. The forge is registered as an identity provider, and each
# role accepts a token only for its own audience and only from the exact subject named here.
# One forge per set of roles: otherwise a job of either forge could save a plan that the other
# forge's apply would use.
# Common failure: a trust policy with a condition on the audience alone. Every repository or
# project on that forge can then take the role.

locals {
  # The audience says what a token is for. A plan job asks for the first, apply and destroy for
  # the second, bootstrap and verify for the third.
  audiences = {
    plan   = "urn:${var.name}:plan"
    deploy = "urn:${var.name}:deploy"
    access = "urn:${var.name}:access"
  }

  # GitHub: the subject also names the workflow file, so a new file on main gets no role.
  # It needs the subject template [repo, ref, workflow_ref] on the repository (docs/setup/github-form.md).
  # Bootstrap and verify run in a reusable workflow. Bind the caller and the job workflow
  # separately so that the same caller cannot give the access jobs the deploy role.
  github_workflows = {
    plan   = ["plan.yml"]
    deploy = ["apply.yml", "destroy.yml"]
    access = ["apply.yml"]
  }

  github_job_workflows = {
    access = ["cluster-access.yml"]
    deploy = ["apply.yml", "destroy.yml"]
  }

  # The GitLab base subject ends in ref_protected:true for every role.
  # GitLab appends the deployment tier to the subject only for jobs that name an environment.
  # Apply and destroy are the only jobs with the production tier in the reviewed pipeline.
  issuer = var.github != null ? "token.actions.githubusercontent.com" : try(var.gitlab.host, "")
  subjects = {
    for role, files in local.github_workflows : role => var.github != null ? [
      for file in files :
      "repo:${var.github.repo_claim}:ref:refs/heads/main:workflow_ref:${var.github.repository}/.github/workflows/${file}@refs/heads/main"
    ] : [role == "deploy" ? "${try(var.gitlab.subject, "")}:deployment_tier:production" : try(var.gitlab.subject, "")]
  }
}

# An account can hold one identity provider for each issuer address. If yours already has this
# one, give its ARN in oidc_provider_arn and add the three audiences to it.
# For GitLab, AWS fetches the signing keys from the instance's address over the internet, so its
# discovery document and key set must be readable from there. A publicly trusted certificate is the simple way;
# docs/setup/running-gitlab-ce.md says what an authority of your own needs.
resource "aws_iam_openid_connect_provider" "forge" {
  count          = var.oidc_provider_arn == null ? 1 : 0
  url            = "https://${local.issuer}"
  client_id_list = values(local.audiences)
}

# All three roles depend on this read when reusing an administrator-managed provider.
data "aws_iam_openid_connect_provider" "existing" {
  count = var.oidc_provider_arn == null ? 0 : 1
  arn   = var.oidc_provider_arn

  lifecycle {
    postcondition {
      condition     = length(setsubtract(values(local.audiences), self.client_id_list)) == 0
      error_message = "The existing OIDC provider is missing these audiences: ${join(", ", sort(tolist(setsubtract(values(local.audiences), self.client_id_list))))}. Add them to its client ID list before creating the pipeline roles."
    }
  }
}

locals {
  provider_arn = var.oidc_provider_arn != null ? one(data.aws_iam_openid_connect_provider.existing[*].arn) : one(aws_iam_openid_connect_provider.forge[*].arn)
}

data "aws_iam_policy_document" "trust" {
  for_each = local.audiences

  statement {
    sid     = var.github != null ? "GitHubActions" : "GitLabCI"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.issuer}:aud"
      values   = [each.value]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.issuer}:sub"
      values   = local.subjects[each.key]
    }
    dynamic "condition" {
      for_each = try(var.gitlab.project_id, null) != null ? [var.gitlab.project_id] : []
      content {
        test     = "StringEquals"
        variable = "${local.issuer}:project_id"
        values   = [condition.value]
      }
    }
    dynamic "condition" {
      for_each = var.github != null && contains(keys(local.github_job_workflows), each.key) ? [local.github_job_workflows[each.key]] : []
      content {
        test     = "StringEquals"
        variable = "${local.issuer}:job_workflow_ref"
        values   = [for file in condition.value : "${var.github.repository}/.github/workflows/${file}@refs/heads/main"]
      }
    }
  }
}
