# Purpose: the root that gives the pipeline its three AWS roles. An administrator applies it once,
# from a terminal, with the administrator's own sign-in.
# Common failure: letting the pipeline apply this root. A pipeline that can change its own trust
# can give itself any permission.
terraform {
  required_version = "~> 1.15"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Its own state object. The pipeline's roles get no access to it; see roles.tf.
  backend "s3" {}
}

provider "aws" {
  region = var.region
}
