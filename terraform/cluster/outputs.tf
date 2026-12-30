# Purpose: the few facts later jobs need. None of them is a secret.
# Common failure: an output that carries a credential; a saved plan and the job log would then hold it.

output "cluster_id" {
  description = "OpenShift Cluster Manager's ID for the cluster."
  value       = rhcs_cluster_rosa_hcp.this.id
}

output "oidc_config_id" {
  description = "OpenShift Cluster Manager's ID for the cluster's OIDC configuration."
  value       = rhcs_rosa_oidc_config.this.id
}

output "region" {
  description = "The cluster's AWS region, where its secret lies."
  value       = var.region
}

output "admin_secret_name" {
  description = "Name of the secret that holds the administrator's sign-in. The name is not a secret."
  value       = aws_secretsmanager_secret.admin.name
}

output "sign_in" {
  description = "With the input sign_in: the job's name on the cluster, and the number of its temporary administrator. scripts/first-admin.sh reads both."
  value = var.sign_in == null ? null : {
    pipeline_user = "${var.sign_in.issuer}#${var.sign_in.pipeline}"
    first_admin   = var.sign_in.first_admin
  }
}

output "api_url" {
  description = "The cluster's API address."
  value       = rhcs_cluster_rosa_hcp.this.api_url
}

output "console_url" {
  description = "The web console address."
  value       = rhcs_cluster_rosa_hcp.this.console_url
}

output "current_version" {
  description = "The version the control plane is running now, which can lag the requested one."
  value       = rhcs_cluster_rosa_hcp.this.current_version
}

output "workers" {
  description = "How many workers the pools in pools.tf ask for. Verify gives them some minutes to get ready."
  value = sum(concat([0], [for pool in rhcs_hcp_machine_pool.workers :
  pool.autoscaling.enabled ? pool.autoscaling.min_replicas : pool.replicas]))
}

output "state" {
  description = "The cluster's state as OpenShift Cluster Manager reports it."
  value       = rhcs_cluster_rosa_hcp.this.state
}
