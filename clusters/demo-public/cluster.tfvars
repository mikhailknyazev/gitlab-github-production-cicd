# A second example: the same cluster with a public API, which needs no runner inside its network.
# It suits a first test. Replace each value in angle brackets (docs/setup/first-setup.md, step 6), and put this
# repository's address into root-application.yaml. Before the first plan, add "demo-public" to the pipeline's
# list of clusters and to cluster_names in terraform/pipeline-trust, and let an administrator apply that folder
# again.
cluster_name        = "demo-public"
region              = "<region>"
private             = false
private_subnet_ids  = ["<private-subnet-a>", "<private-subnet-b>", "<private-subnet-c>"]
public_subnet_ids   = ["<public-subnet-a>", "<public-subnet-b>", "<public-subnet-c>"]
availability_zones  = ["<region>a", "<region>b", "<region>c"]
account_role_prefix = "<account-role-prefix>"
creator_arn         = "<arn-of-the-deploy-role>"
openshift_version   = "<openshift-version>"
channel             = "stable-<minor>"

# The version of the worker pools. Set it only after the control plane runs that version, in a change
# of its own. If you never set it, Terraform leaves their version alone. Once it is set, keep it
# (docs/operations/day2-and-production.md says why).
# worker_openshift_version = "<openshift-version>"

# The VPC's IPv4 range. Without this line, Red Hat's default applies, and nobody can change it later.
# machine_cidr = "<the-vpc-ipv4-range>"

# Delete protection is on by default. This file is for a test cluster with an end date, so it is
# off from the first apply. Delete this line for a cluster that stays.
delete_protection = false

worker_instance_type = "m7i.xlarge"
workers_per_zone     = 1

tags = {
  "cost-center" = "<cost-center>"
  "environment" = "<environment>"
}
