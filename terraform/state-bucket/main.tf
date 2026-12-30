# Purpose: the one S3 bucket that holds the Terraform state of every cluster, and each saved plan
# until it is applied. An administrator applies this root once, from a terminal. The pipeline's
# roles can read and write single objects in the bucket and cannot change the bucket itself.
# Common failure: a state bucket without versioning. One bad write then leaves nothing to go back to.
terraform {
  required_version = "~> 1.15"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
  # No backend block: this root comes before the bucket exists, so its small state stays
  # with the administrator. It holds no secret.
}

provider "aws" {
  region = var.region
}

variable "region" {
  description = "AWS region of the bucket. Give the same value to the pipeline as STATE_REGION."
  type        = string
}

variable "bucket_name" {
  description = "Name of the bucket. Give the same value to the pipeline as STATE_BUCKET."
  type        = string
}

variable "keep_old_versions_days" {
  description = "Days to keep an overwritten copy of a state object. Old copies hold old secrets."
  type        = number
  default     = 90
}

# Checkov's findings on this bucket, each accepted for a stated reason. The gate's Checkov step
# fails on any other finding, and on a new one.
resource "aws_s3_bucket" "state" {
  #checkov:skip=CKV_AWS_145:S3 encrypts every object at rest; the three roles' policies decide who reads, and a customer key would be one more policy to keep in step with them.
  #checkov:skip=CKV_AWS_144:Versioning keeps the old copies; a copy in a second region would be a second home for every administrator's password.
  #checkov:skip=CKV_AWS_18:Turn on CloudTrail data events for this bucket when reads must be recorded; a log bucket would be one more bucket to protect.
  #checkov:skip=CKV2_AWS_62:Nothing reacts to changes of state, so there is nobody to notify.
  bucket = var.bucket_name

  lifecycle {
    prevent_destroy = true
  }
}

# Every write keeps the copy before it, so a damaged state can be taken back.
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-old-copies-of-state"
    status = "Enabled"
    filter {
      prefix = "clusters/"
    }

    noncurrent_version_expiration {
      noncurrent_days = var.keep_old_versions_days
    }
  }

  # A saved plan holds secrets in clear text and is of use for minutes. One day is the shortest
  # time that S3 offers. In a versioned bucket a removed object leaves an old copy behind, so the
  # old copies and the markers of removed plans go as well.
  rule {
    id     = "expire-saved-plans"
    status = "Enabled"
    filter {
      prefix = "plans/"
    }

    expiration {
      days = 1
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }

  # An upload that never finished costs money and holds part of a state or a plan.
  rule {
    id     = "abort-unfinished-uploads"
    status = "Enabled"
    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  rule {
    id     = "remove-markers-of-expired-plans"
    status = "Enabled"
    filter {
      prefix = "plans/"
    }

    expiration {
      expired_object_delete_marker = true
    }
  }

  depends_on = [aws_s3_bucket_versioning.state]
}

# State travels over TLS or not at all.
data "aws_iam_policy_document" "tls_only" {
  statement {
    sid       = "RefuseRequestsWithoutTLS"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.tls_only.json

  depends_on = [aws_s3_bucket_public_access_block.state]
}

output "state_bucket" {
  description = "Give this to the pipeline as STATE_BUCKET, and to pipeline-trust as state_bucket."
  value       = aws_s3_bucket.state.bucket
}
