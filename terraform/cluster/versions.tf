# Purpose: pin Terraform and both providers, and keep state in S3 with locking in S3 itself.
# Common failure: a provider constraint such as ">= 6.0" with no committed lock file,
# so a fresh runner silently takes a newer provider than the one you tested.
terraform {
  required_version = "~> 1.15"

  required_providers {
    rhcs = {
      source  = "terraform-redhat/rhcs"
      version = "1.7.14"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Partial configuration: scripts/lib.sh passes the bucket, the region,
  # the key (one per cluster) and use_lockfile=true at init time.
  backend "s3" {}
}

# Reads RHCS_CLIENT_ID and RHCS_CLIENT_SECRET from the job's environment.
provider "rhcs" {}

provider "aws" {
  region = var.region

  default_tags {
    tags = local.tags
  }
}
