# Purpose: the starter for a private cluster API on GitHub. GitHub tells AWS CodeBuild that a job
# waits; if the job passes the three filters below, CodeBuild starts one container in the cluster's
# network, gives it that one job and ends it. An administrator applies this root once, from a
# terminal. The pipeline's roles can neither read nor change it.
# Common failure: a runner that stays on. Any workflow on any branch that names its label gets it.
#
# Before the first apply, store the access token for GitHub in CodeBuild, once for each account and
# region (docs/setup/github-form.md). It never enters this root, its state or the service role.
# The state does hold the webhook's secret and its address, and a removal prints the address. Who
# has both could send CodeBuild an event of their own, past the filters. So only administrators
# read this state, and the output of a removal is not kept.
terraform {
  required_version = "~> 1.15"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Its own state object, as for terraform/pipeline-trust.
  backend "s3" {}
}

provider "aws" {
  region = var.region
}

variable "region" {
  description = "AWS region of the cluster and its VPC."
  type        = string
}

variable "name" {
  description = "Name of the CodeBuild project. Set the repository variable CLUSTER_API_CODEBUILD to the same value."
  type        = string
  default     = "cluster-access"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,40}$", var.name))
    error_message = "Use lower-case letters, digits and hyphens, at most 41 characters."
  }
}

variable "repository" {
  description = "The one GitHub repository whose jobs may start a machine, as owner/name."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.repository))
    error_message = "Give owner/name, without https:// and without .git."
  }
}

variable "deployer_ids" {
  description = "Numeric GitHub account IDs of the people in LIFECYCLE_ACTORS. A name can change its owner, an ID cannot. Read one with: gh api users/NAME --jq .id"
  type        = list(string)

  validation {
    condition     = length(var.deployer_ids) > 0 && alltrue([for id in var.deployer_ids : can(regex("^[1-9][0-9]*$", id))])
    error_message = "Give at least one account ID, digits only."
  }
}

variable "vpc_id" {
  description = "The cluster's VPC, or one that is connected to it."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnets for the machines, with a NAT gateway as their way out. Best subnets of their own: the service role may create and delete network interfaces in them."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) > 0
    error_message = "Give at least one private subnet."
  }
}

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

locals {
  account = data.aws_caller_identity.current.account_id
  ec2     = "arn:${data.aws_partition.current.partition}:ec2:${var.region}:${local.account}"
  subnets = [for id in var.subnet_ids : "${local.ec2}:subnet/${id}"]
  project = "arn:${data.aws_partition.current.partition}:codebuild:${var.region}:${local.account}:project/${var.name}"
}

# No rule for traffic that comes in. Going out, HTTPS is enough: the forge, AWS, the tools'
# downloads and the cluster's API all answer on 443. The VPC's own DNS needs no rule.
resource "aws_security_group" "machine" {
  name        = "${var.name}-machine"
  description = "One-job machines that bootstrap and verify a private cluster"
  vpc_id      = var.vpc_id
}

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.machine.id
  description       = "HTTPS to the forge, AWS and the cluster API"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_cloudwatch_log_group" "machine" {
  #checkov:skip=CKV_AWS_158:The log says that a runner started and ended. The job's own output is in GitHub.
  #checkov:skip=CKV_AWS_338:Who started what stands in GitHub's run list; this log only helps when a machine does not start.
  name              = "/aws/codebuild/${var.name}"
  retention_in_days = 30
}

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["codebuild.amazonaws.com"]
    }

    # Only this project may use the role, not another CodeBuild project in the account.
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [local.project]
    }
  }
}

# Whatever this role may do, a job on the machine may do too: CodeBuild hands the role to the
# container. So it can write its log and connect a machine to the named subnets, and no more. In
# particular it can read no secret and no state; for those the job shows its own ID token.
data "aws_iam_policy_document" "machine" {
  statement {
    sid       = "Log"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.machine.arn}:*"]
  }

  statement {
    sid       = "CreateInterface"
    actions   = ["ec2:CreateNetworkInterface"]
    resources = concat(local.subnets, ["${local.ec2}:security-group/${aws_security_group.machine.id}", "${local.ec2}:network-interface/*"])
  }

  statement {
    sid       = "DeleteInterface"
    actions   = ["ec2:DeleteNetworkInterface"]
    resources = ["*"]

    # Before each build CodeBuild asks whether this is allowed and names no interface. Without the
    # word IfExists the answer is no, and no machine starts.
    condition {
      test     = "ArnEqualsIfExists"
      variable = "ec2:Subnet"
      values   = local.subnets
    }
  }

  statement {
    sid       = "LendInterfaceToCodeBuild"
    actions   = ["ec2:CreateNetworkInterfacePermission"]
    resources = ["${local.ec2}:network-interface/*"]

    condition {
      test     = "StringEquals"
      variable = "ec2:AuthorizedService"
      values   = ["codebuild.amazonaws.com"]
    }

    condition {
      test     = "ArnEquals"
      variable = "ec2:Subnet"
      values   = local.subnets
    }
  }

  # AWS cannot limit these reads to one network.
  statement {
    sid = "ReadNetwork"
    actions = [
      "ec2:DescribeDhcpOptions", "ec2:DescribeNetworkInterfaces", "ec2:DescribeSecurityGroups",
      "ec2:DescribeSubnets", "ec2:DescribeVpcs",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role" "machine" {
  name               = "${var.name}-machine"
  description        = "Service role of the CodeBuild project ${var.name}: log and network interface only"
  assume_role_policy = data.aws_iam_policy_document.trust.json
}

resource "aws_iam_role_policy" "machine" {
  name   = "log-and-network-interface"
  role   = aws_iam_role.machine.id
  policy = data.aws_iam_policy_document.machine.json
}

resource "aws_codebuild_project" "machine" {
  name          = var.name
  description   = "One container for one waiting job of ${var.repository}"
  service_role  = aws_iam_role.machine.arn
  build_timeout = 110 # minutes; the bootstrap job ends itself after 100

  # Two clusters at once may each have one job that ends and one that starts. A job above the limit
  # gets no machine and waits in GitHub until somebody re-runs it.
  concurrent_build_limit = 4

  source {
    type            = "GITHUB"
    location        = "https://github.com/${var.repository}.git"
    git_clone_depth = 1
    # CodeBuild ignores this file for a runner job. Only a direct start reads it, and then does nothing.
    buildspec = yamlencode({ version = "0.2", phases = { build = { commands = ["echo 'This project only runs waiting GitHub jobs.'"] } } })
  }

  environment {
    type            = "LINUX_CONTAINER"
    compute_type    = "BUILD_GENERAL1_SMALL"
    image           = "aws/codebuild/standard:7.0"
    privileged_mode = false
  }

  vpc_config {
    vpc_id             = var.vpc_id
    subnets            = var.subnet_ids
    security_group_ids = [aws_security_group.machine.id]
  }

  logs_config {
    cloudwatch_logs {
      group_name = aws_cloudwatch_log_group.machine.name
    }
  }

  artifacts {
    type = "NO_ARTIFACTS"
  }

  depends_on = [aws_iam_role_policy.machine]
}

# The three filters are rules that GitHub Free does not enforce for a runner. All must match.
# They are in AWS, so no commit can change them. CodeBuild refuses a filter for the branch here:
# a listed person's workflow named apply gets a machine from any branch. The branch is checked by
# AWS when the job asks for its role, because the job's ID token names it.
resource "aws_codebuild_webhook" "waiting_job" {
  project_name = aws_codebuild_project.machine.name
  build_type   = "BUILD"

  filter_group {
    filter {
      type    = "EVENT"
      pattern = "WORKFLOW_JOB_QUEUED"
    }

    filter {
      type    = "ACTOR_ACCOUNT_ID"
      pattern = "^(${join("|", var.deployer_ids)})$"
    }

    # The name of the calling workflow, apply.yml, not of cluster-access.yml.
    filter {
      type    = "WORKFLOW_NAME"
      pattern = "^apply$"
    }
  }
}

output "cluster_api_codebuild" {
  description = "Value for the repository variable CLUSTER_API_CODEBUILD."
  value       = aws_codebuild_project.machine.name
}

output "machine_security_group" {
  description = "Security group of the machines. When their addresses lie outside machine_cidr, admit this group on the cluster's endpoint."
  value       = aws_security_group.machine.id
}
