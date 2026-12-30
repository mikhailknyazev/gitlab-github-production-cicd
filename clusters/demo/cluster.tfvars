# One cluster, one small file. Every change to it goes through a review.
# Replace each value in angle brackets. The table in docs/setup/first-setup.md, step 6, says where each one comes
# from. A version looks like 4.22.27, and its channel like stable-4.22. The plan stops at a value that cannot be
# right.
cluster_name        = "demo"
region              = "<region>"
private             = true
private_subnet_ids  = ["<private-subnet-a>", "<private-subnet-b>", "<private-subnet-c>"]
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

# For a public API and ingress, set private = false and add one public subnet per zone:
# public_subnet_ids = ["<public-subnet-a>", "<public-subnet-b>", "<public-subnet-c>"]

# A cluster that stays can do without an administrator's password. Decide before the create, nobody can change it later:
# docs/setup/sign-in-without-a-password.md has the setting "sign_in", and what it means for your people's sign-in.

worker_instance_type = "m7i.xlarge"
workers_per_zone     = 1

tags = {
  "cost-center" = "<cost-center>"
  "environment" = "<environment>"
}
