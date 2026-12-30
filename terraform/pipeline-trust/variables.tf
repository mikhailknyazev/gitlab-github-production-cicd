# Purpose: everything an administrator decides about the pipeline's access, in one reviewed file.
# Common failure: a subject with a wildcard "to make it work". It then matches branches and
# workflows that nobody meant to trust.

variable "region" {
  description = "AWS region of the clusters, the state bucket and the secrets."
  type        = string
}

variable "name" {
  description = "Prefix of the three roles: <name>-plan, <name>-deploy and <name>-access."
  type        = string
  default     = "cluster-lifecycle"

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9_+=,.@-]{0,56}$", var.name))
    error_message = "Use an IAM role prefix of at most 57 characters, beginning with a letter or digit."
  }
}

variable "github" {
  description = <<-EOT
    Set this, or gitlab, to trust a GitHub repository. One forge per set of roles: a plan written
    from one forge must never be applied from another. repo_claim is the repository as the token's subject
    carries it: "<owner>@<owner-id>/<repo>@<repo-id>" for a repository on the immutable format,
    or "<owner>/<repo>" on the older format. repository is always "<owner>/<repo>".
  EOT
  type = object({
    repo_claim = string
    repository = string
  })
  default = null
}

variable "gitlab" {
  description = <<-EOT
    Set this, or github, to trust a project on a GitLab instance. host is the instance's host name without
    "https://". subject is the exact subject of a job on the protected default branch, for
    example "project_path:<group>/<project>:ref_type:branch:ref:main:ref_protected:true". Configure the project
    to append deployment_tier to tokens with an environment. The deploy trust adds
    ":deployment_tier:production" to the base subject. project_id is for gitlab.com only, and a must there:
    the project's number, which stays with the project when its path changes hands.
  EOT
  type = object({
    host       = string
    subject    = string
    project_id = optional(string)
  })
  default = null

  validation {
    condition     = var.gitlab == null || !can(regex("[*?]|:deployment_tier:", var.gitlab.subject))
    error_message = "Give the exact base subject without a wildcard or deployment_tier. The deploy trust adds the tier."
  }

  validation {
    condition     = var.gitlab == null || endswith(var.gitlab.subject, ":ref_protected:true")
    error_message = "The GitLab base subject must end in :ref_protected:true."
  }

  # AWS compares this number for gitlab.com alone. For any other server the key is unknown, so every sign-in would be refused.
  validation {
    condition     = var.gitlab == null || (try(var.gitlab.host, "") == "gitlab.com" ? can(regex("^[0-9]+$", var.gitlab.project_id)) : try(var.gitlab.project_id, null) == null)
    error_message = "With host gitlab.com, give the project's number in project_id. With a GitLab server of your own, leave project_id out."
  }

  validation {
    condition     = (var.github == null) != (var.gitlab == null)
    error_message = "Set github or gitlab, exactly one. A second forge gets its own roles, under another name and for other clusters."
  }
}

variable "cluster_names" {
  description = <<-EOT
    The clusters this pipeline may create, change and destroy. Nothing else is in reach. A cluster
    belongs to one set of roles, so its saved plans come from one forge only.
  EOT
  type        = list(string)

  validation {
    condition     = length(var.cluster_names) > 0 && alltrue([for n in var.cluster_names : can(regex("^[a-z][-a-z0-9]{1,18}[a-z0-9]$", n))])
    error_message = "List at least one cluster name of 3 to 20 lowercase letters, digits or hyphens."
  }

  validation {
    condition     = length(var.cluster_names) <= 4 && length(distinct(var.cluster_names)) == length(var.cluster_names)
    error_message = "List each cluster once, and four at most. The roles name every operator role in full, and IAM limits the size of a role's policies. Give a further group of clusters its own set of roles."
  }
}

variable "state_bucket" {
  description = "The S3 bucket that holds the clusters' Terraform state."
  type        = string
}

variable "red_hat_plan_secret_name" {
  description = "Exact name of the existing Red Hat service-account secret used by plan, with OCM Cluster Viewer only."
  type        = string
  default     = "red-hat-plan"

  validation {
    condition     = can(regex("^[a-zA-Z0-9/_+=.@-]{1,512}$", var.red_hat_plan_secret_name))
    error_message = "Give a Secrets Manager secret name without an ARN."
  }

  validation {
    condition     = !contains([for n in var.cluster_names : "rosa/${n}/admin"], var.red_hat_plan_secret_name)
    error_message = "The plan account secret must be separate from the cluster administrator secrets."
  }
}

variable "red_hat_deploy_secret_name" {
  description = "Exact name of the existing Red Hat writer service-account secret used by apply and destroy."
  type        = string
  default     = "red-hat-deploy"

  validation {
    condition     = can(regex("^[a-zA-Z0-9/_+=.@-]{1,512}$", var.red_hat_deploy_secret_name))
    error_message = "Give a Secrets Manager secret name without an ARN."
  }

  validation {
    condition     = var.red_hat_deploy_secret_name != var.red_hat_plan_secret_name && !contains([for n in var.cluster_names : "rosa/${n}/admin"], var.red_hat_deploy_secret_name)
    error_message = "The deploy account secret must be separate from the plan and cluster administrator secrets."
  }
}

variable "account_role_prefix" {
  description = "Prefix of the account-wide installer, support and worker roles."
  type        = string
}

variable "gitops_repo_secret_name" {
  description = <<-EOT
    Optional. Exact name of the Secrets Manager secret that holds Argo CD's read-only credential
    for a private repository (README-example.md, step 2, names its keys). It must exist. Leave it
    unset when Argo CD can read the repository without a credential.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.gitops_repo_secret_name == null || can(regex("^[a-zA-Z0-9/_+=.@-]{1,512}$", var.gitops_repo_secret_name))
    error_message = "Give a Secrets Manager secret name without an ARN."
  }

  validation {
    condition     = !contains([var.red_hat_plan_secret_name, var.red_hat_deploy_secret_name], var.gitops_repo_secret_name == null ? "" : var.gitops_repo_secret_name)
    error_message = "The GitOps repository credential must be separate from the Red Hat service-account secrets."
  }
}

variable "oidc_provider_arn" {
  description = <<-EOT
    Optional. The ARN of an identity provider for the forge's issuer that already exists in this
    account. AWS holds one provider for each issuer address, so creating a second one fails. Add
    the three audiences of the output "audiences" to its client IDs. Unset: the provider is created here.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.oidc_provider_arn == null || var.oidc_provider_arn == "${local.iam}:oidc-provider/${local.issuer}"
    error_message = "The existing provider ARN must name this account and the exact issuer chosen by github or gitlab."
  }
}

variable "cluster_issuer_host" {
  description = <<-EOT
    The host of the issuer that Red Hat gives a cluster's managed OIDC configuration, as Red Hat's
    documentation shows it. The deploy role may create and tag identity providers for this host only.
  EOT
  type        = string
  default     = "oidc.op1.openshiftapps.com"
}
