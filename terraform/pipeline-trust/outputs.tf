# Purpose: the few names the pipeline needs. They are identifiers, not secrets, and they go
# into the forge as plain variables.
# Common failure: storing a role's ARN as a "secret" and believing that this protects the role.
# The trust policy protects it.

output "plan_role_arn" {
  description = "The role for plan jobs."
  value       = aws_iam_role.this["plan"].arn
}

output "deploy_role_arn" {
  description = "The role for apply and destroy jobs. Also the cluster's creator_arn."
  value       = aws_iam_role.this["deploy"].arn
}

output "access_role_arn" {
  description = "The role for bootstrap and verify jobs: it reads the cluster's sign-in and changes no AWS object."
  value       = aws_iam_role.this["access"].arn
}

output "audiences" {
  description = "The audience a job asks for when it requests its token."
  value       = local.audiences
}
