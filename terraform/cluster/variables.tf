# Purpose: everything one cluster needs, in one small file per cluster (clusters/<name>/cluster.tfvars).
# Common failure: changing a fixed-at-birth input (the name, the subnets, private) after create;
# the plan shows an update and the apply refuses it. scripts/plan-gate.jq stops that at plan time.

variable "cluster_name" {
  description = "Cluster name; also the prefix of its eight operator roles."
  type        = string

  validation {
    condition     = can(regex("^[a-z][-a-z0-9]{1,18}[a-z0-9]$", var.cluster_name))
    error_message = "Use 3 to 20 lowercase letters, digits or hyphens, starting with a letter. The limit is this example's own, so that role names stay readable."
  }
}

variable "region" {
  description = "AWS region of the cluster."
  type        = string

  # The checks in this file also stop a value that still has the example's angle brackets. A plan is the
  # first step that reads a cluster's own file; "make check" never does.
  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]+$", var.region))
    error_message = "Give an AWS region, for example eu-central-1."
  }
}

variable "private_subnet_ids" {
  description = "Private subnets that already exist, one per availability zone."
  type        = list(string)

  validation {
    condition = (
      alltrue([for id in var.private_subnet_ids : can(regex("^subnet-[0-9a-f]+$", id))]) &&
      length(distinct(var.private_subnet_ids)) == length(var.private_subnet_ids)
    )
    error_message = "Give each private subnet by its ID, subnet-..., and none twice."
  }
}

variable "public_subnet_ids" {
  description = "Existing public subnets for public API and ingress, one per private subnet's zone. Leave empty for a private cluster."
  type        = list(string)
  default     = []

  validation {
    condition = var.private ? length(var.public_subnet_ids) == 0 : (
      length(var.public_subnet_ids) == length(var.private_subnet_ids) &&
      length(distinct(var.public_subnet_ids)) == length(var.public_subnet_ids) &&
      length(setintersection(var.private_subnet_ids, var.public_subnet_ids)) == 0
    )
    error_message = "For a public cluster, provide one distinct public subnet per private subnet's zone. For a private cluster, omit public_subnet_ids."
  }

  validation {
    condition     = alltrue([for id in var.public_subnet_ids : can(regex("^subnet-[0-9a-f]+$", id))])
    error_message = "Give each public subnet by its ID, subnet-..."
  }
}

variable "availability_zones" {
  description = "The zones of the private subnets, in the same order."
  type        = list(string)

  validation {
    condition     = alltrue([for zone in var.availability_zones : startswith(zone, var.region) && zone != var.region])
    error_message = "Give zones of the cluster's own region, for example eu-central-1a in eu-central-1."
  }

  validation {
    condition     = length(var.availability_zones) == length(var.private_subnet_ids)
    error_message = "Give as many zones as private subnets, in the same order."
  }
}

variable "private" {
  description = "Keep the cluster's API and ingress off the internet. Fixed when the cluster is created."
  type        = bool
  default     = true
}

variable "account_role_prefix" {
  description = "Prefix of the account-wide installer, support and worker roles, created once per account."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9+=,.@_-]+$", var.account_role_prefix))
    error_message = "Give the prefix that you used with rosa create account-roles."
  }
}

variable "creator_arn" {
  description = "A stable ARN recorded as the cluster's creator: the deploy role's ARN, not a session ARN."
  type        = string

  validation {
    condition     = can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:(role|user)/", var.creator_arn))
    error_message = "Give the deploy role's ARN, arn:aws:iam::<account>:role/<name>. terraform/pipeline-trust prints it as deploy_role_arn."
  }
}

variable "openshift_version" {
  description = "Exact OpenShift version, for example 4.22.9. A later change schedules an upgrade."
  type        = string

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.openshift_version))
    error_message = "Give all three numbers of a released version, for example 4.22.9. \"rosa list versions --hosted-cp\" shows them."
  }
}

variable "channel" {
  description = "Update channel of that minor version, for example stable-4.22."
  type        = string

  validation {
    condition     = can(regex("^(candidate|fast|stable|eus)-[0-9]+\\.[0-9]+$", var.channel))
    error_message = "Give a channel with its minor version, for example stable-4.22."
  }
}

variable "upgrade_acknowledgements_for" {
  description = "Target minor version to acknowledge for an upgrade, for example \"5.0\"; null otherwise."
  type        = string
  default     = null

  # Without quotation marks, 5.0 is a number and arrives here as "5".
  validation {
    condition     = var.upgrade_acknowledgements_for == null || can(regex("^[0-9]+\\.[0-9]+$", var.upgrade_acknowledgements_for))
    error_message = "Give the first two numbers of the new version in quotation marks, for example \"5.0\"."
  }
}

variable "worker_openshift_version" {
  description = "Exact OpenShift version of the worker pools, for example 4.22.9; null leaves it alone. Once set, keep it. A later change schedules an upgrade of every pool."
  type        = string
  default     = null

  validation {
    condition     = var.worker_openshift_version == null || can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.worker_openshift_version))
    error_message = "Give all three numbers of a released version, for example 4.22.9, or leave the input out."
  }
}

variable "worker_instance_type" {
  description = "Instance type of the pools the cluster is born with."
  type        = string
  default     = "m7i.xlarge"
}

variable "workers_per_zone" {
  description = "Workers in each default pool; the cluster starts with this number in every zone."
  type        = number
  default     = 1

  validation {
    condition     = var.workers_per_zone >= 1 && floor(var.workers_per_zone) == var.workers_per_zone
    error_message = "Use a whole number of at least 1."
  }

  validation {
    condition     = length(var.private_subnet_ids) * var.workers_per_zone >= 2
    error_message = "The cluster needs at least two workers in all: Argo CD's pods must have somewhere to run."
  }
}

variable "sign_in" {
  description = "One outside issuer whose tokens the cluster accepts, instead of an administrator with a password. Fixed when the cluster is created."
  type = object({
    issuer    = string                     # https://gitlab.example.com, or https://token.actions.githubusercontent.com
    pipeline  = string                     # the "sub" in the ID token of the bootstrap and verify jobs
    audiences = optional(list(string), []) # further audiences, for example the client ID of people's command line
    # For an issuer that only this pipeline uses: { project_id = "42", ref_protected = "true" }, on GitHub
    # { repository_id = "42" }. The number stays the project's own when its path is renamed or given to another.
    # People's tokens carry none of them.
    required_claims = optional(map(string), {})
    first_admin     = optional(number, 1) # raise it by one for a new temporary administrator
    issuer_ca       = optional(string)    # the authority's certificate (PEM), if no public authority signed the issuer's
  })
  default = null

  validation {
    condition     = var.sign_in == null || can(regex("^https://[^/?#@[:space:]]+(/[^?#@[:space:]]*[^/?#@[:space:]])?$", var.sign_in.issuer))
    error_message = "Give the issuer as its tokens name it: https, no slash at the end."
  }

  validation {
    condition = var.sign_in == null || can(regex(
      startswith(try(var.sign_in.issuer, ""), "https://token.actions.githubusercontent.com") ?
      "^repo:[^:*[:space:]]+:ref:refs/heads/[^:*[:space:]]+:workflow_ref:[^:*[:space:]]+/[.]github/workflows/[^:*/[:space:]]+@refs/heads/[^:*[:space:]]+$" :
      "^project_path:[^:*[:space:]]+:ref_type:branch:ref:[^:*[:space:]]+:ref_protected:true$",
    var.sign_in.pipeline))
    error_message = "Name one exact subject. GitLab, on a protected branch: project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true, the base subject that terraform/pipeline-trust takes. GitHub: the subject of apply.yml, repo:platform/clusters:ref:refs/heads/main:workflow_ref:platform/clusters/.github/workflows/apply.yml@refs/heads/main."
  }

  validation {
    # Every repository on GitHub gets its tokens from this one issuer and chooses the audience itself.
    condition     = var.sign_in == null || !startswith(try(var.sign_in.issuer, ""), "https://token.actions.githubusercontent.com") || can(regex("^[0-9]+$", var.sign_in.required_claims.repository_id))
    error_message = "With GitHub as the issuer, required_claims must name your repository_id. Without it a job of any repository in the world could sign in, as a user without rights."
  }

  validation {
    # The same holds for the projects of everybody on GitLab.com. On a GitLab of your own, a path that is given
    # away takes the administrator's right with it. Only people's tokens are a reason to leave the number out.
    condition = (
      try(startswith(var.sign_in.issuer, "https://token.actions.githubusercontent.com"), true) ||
      can(regex("^[0-9]+$", var.sign_in.required_claims.project_id)) ||
      (try(var.sign_in.issuer, "") != "https://gitlab.com" && length(try(var.sign_in.audiences, [])) > 0)
    )
    error_message = "With GitLab as the issuer, required_claims must name your project_id. Only a GitLab of your own through which people sign in, with their audience in audiences, may leave it out."
  }

  validation {
    # The cluster knows people and jobs by "sub" alone. With an audience of the AWS roles, each job that
    # asks for such a role, plan too, could sign in to the cluster as its administrator.
    condition     = var.sign_in == null || alltrue([for audience in try(var.sign_in.audiences, []) : !startswith(audience, "urn:")]) && length(try(var.sign_in.audiences, [])) <= 8
    error_message = "Give at most eight further audiences, and none that begins with urn: the pipeline's own tokens use those."
  }
}

variable "delete_protection" {
  description = "Keep true. Turning it off is its own reviewed change, made before a destroy."
  type        = bool
  default     = true
}

variable "machine_cidr" {
  description = "The VPC's IPv4 CIDR, set at cluster creation. Null leaves the default to RHCS."
  type        = string
  default     = null

  validation {
    condition     = var.machine_cidr == null || can(cidrnetmask(var.machine_cidr))
    error_message = "Give the IPv4 CIDR of the cluster's VPC."
  }
}

variable "tags" {
  description = "Cost and ownership tags for everything the service creates in AWS for this cluster."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for name, value in var.tags : can(regex("^[^<>]+$", name)) && can(regex("^[^<>]*$", value))])
    error_message = "Replace the example's tags. AWS refuses angle brackets, and it says so only during the create."
  }
}
