# Purpose: one alarm on the whole AWS bill, applied once by an administrator. Every other guard in
# this repository belongs to one pipeline run. This one still watches when no pipeline is running,
# and it tells you when a cluster that should be gone is still being paid for.
# Common failure: an alarm that is silent when its data stops arriving. Here missing data counts
# as an alarm, because a guard that sees nothing must not look the same as a bill under the limit.

terraform {
  required_version = "~> 1.15"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

# AWS stores billing metrics in this one region, whatever region the clusters run in.
provider "aws" {
  region = "us-east-1"
}

variable "monthly_limit_usd" {
  description = "Estimated charges for the month, in US dollars, at which the alarm fires."
  type        = number

  validation {
    condition     = var.monthly_limit_usd > 0
    error_message = "Give a limit above zero."
  }
}

# Subscribe people to this topic by hand, so that no address is written into Git.
resource "aws_sns_topic" "bill" {
  #checkov:skip=CKV_AWS_26:A CloudWatch alarm cannot publish to a topic that uses the AWS managed key.
  name = "aws-bill-above-limit"
}

resource "aws_cloudwatch_metric_alarm" "bill" {
  alarm_name        = "aws-bill-above-limit"
  alarm_description = "Estimated AWS charges for this month are at or above the limit, or no billing data arrived for a day."

  namespace   = "AWS/Billing"
  metric_name = "EstimatedCharges"
  dimensions  = { Currency = "USD" }
  statistic   = "Maximum"

  # One day. AWS sends the estimate several times a day, so a day without data is itself a finding.
  period              = 86400
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = var.monthly_limit_usd
  treat_missing_data  = "breaching"

  alarm_actions = [aws_sns_topic.bill.arn]
  ok_actions    = [aws_sns_topic.bill.arn]
}

output "topic_arn" {
  description = "The topic to subscribe to. The alarm sends to it when it fires and when it clears."
  value       = aws_sns_topic.bill.arn
}
