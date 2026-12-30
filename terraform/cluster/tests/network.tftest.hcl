mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }

  mock_data "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/TestAccountRole" }
  }

  # The last run applies, so this must look real to the AWS provider's own checks.
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
}
mock_provider "rhcs" {
  # The same, for the certificate's fingerprint.
  mock_resource "rhcs_rosa_oidc_config" {
    defaults = { thumbprint = "0123456789abcdef0123456789abcdef01234567" }
  }

  mock_data "rhcs_hcp_policies" {
    defaults = {
      operator_role_policies = {
        openshift_hcp_image_registry_installer_cloud_credentials_policy        = "arn:aws:iam::aws:policy/TestRegistry"
        openshift_hcp_ingress_operator_cloud_credentials_policy                = "arn:aws:iam::aws:policy/TestIngress"
        openshift_hcp_cluster_csi_drivers_ebs_cloud_credentials_policy         = "arn:aws:iam::aws:policy/TestEBS"
        openshift_hcp_cloud_network_config_controller_cloud_credentials_policy = "arn:aws:iam::aws:policy/TestNetwork"
        openshift_hcp_kube_controller_manager_credentials_policy               = "arn:aws:iam::aws:policy/TestController"
        openshift_hcp_capa_controller_manager_credentials_policy               = "arn:aws:iam::aws:policy/TestCAPA"
        openshift_hcp_control_plane_operator_credentials_policy                = "arn:aws:iam::aws:policy/TestControlPlane"
        openshift_hcp_kms_provider_credentials_policy                          = "arn:aws:iam::aws:policy/TestKMS"
      }
    }
  }
}

variables {
  cluster_name        = "demo"
  region              = "us-east-1"
  availability_zones  = ["us-east-1a", "us-east-1b", "us-east-1c"]
  private_subnet_ids  = ["subnet-11111111111111111", "subnet-22222222222222222", "subnet-33333333333333333"]
  account_role_prefix = "Example"
  creator_arn         = "arn:aws:iam::111122223333:role/cluster-lifecycle-deploy"
  openshift_version   = "4.22.9"
  channel             = "stable-4.22"
}

run "public_ingress_with_private_workers" {
  command = plan

  assert {
    condition     = rhcs_cluster_rosa_hcp.this.aws_billing_account_id == data.aws_caller_identity.current.account_id
    error_message = "The cluster must send the account that owns its infrastructure for billing."
  }

  variables {
    machine_cidr      = "10.0.0.0/16"
    private           = false
    public_subnet_ids = ["subnet-aaaaaaaaaaaaaaaaa", "subnet-bbbbbbbbbbbbbbbbb", "subnet-ccccccccccccccccc"]
  }

  assert {
    condition = (
      !rhcs_cluster_rosa_hcp.this.private &&
      rhcs_cluster_rosa_hcp.this.machine_cidr == "10.0.0.0/16" &&
      toset(rhcs_cluster_rosa_hcp.this.aws_subnet_ids) == setunion(var.private_subnet_ids, var.public_subnet_ids)
    )
    error_message = "A public cluster passes the VPC CIDR and both subnet tiers to Red Hat."
  }

  assert {
    condition = (
      rhcs_cluster_rosa_hcp.this.replicas == 3 &&
      toset(keys(rhcs_hcp_machine_pool.workers)) == toset(["workers-0", "workers-1", "workers-2"])
    )
    error_message = "The three private subnets give three pools and three workers."
  }
}

run "operator_roles_carry_red_hats_tags" {
  command = plan

  assert {
    condition = alltrue([for role in aws_iam_role.operator : (
      role.tags["red-hat-managed"] == "true" && role.tags["rosa_hcp_policies"] == "true" && role.tags["rosa_managed_policies"] == "true"
    )])
    error_message = "Red Hat refuses operator roles without these three tags."
  }

  assert {
    condition = { for role in aws_iam_role.operator : trimprefix(role.name, "${var.cluster_name}-") => "${role.tags["operator_namespace"]}/${role.tags["operator_name"]}" } == {
      "openshift-image-registry-installer-cloud-credentials"        = "openshift-image-registry/installer-cloud-credentials"
      "openshift-ingress-operator-cloud-credentials"                = "openshift-ingress-operator/cloud-credentials"
      "openshift-cluster-csi-drivers-ebs-cloud-credentials"         = "openshift-cluster-csi-drivers/ebs-cloud-credentials"
      "openshift-cloud-network-config-controller-cloud-credentials" = "openshift-cloud-network-config-controller/cloud-credentials"
      "kube-system-kube-controller-manager"                         = "kube-system/kube-controller-manager"
      "kube-system-capa-controller-manager"                         = "kube-system/capa-controller-manager"
      "kube-system-control-plane-operator"                          = "kube-system/control-plane-operator"
      "kube-system-kms-provider"                                    = "kube-system/kms-provider"
    }
    error_message = "Each operator role names its operator, as Red Hat's module does."
  }
}

run "private_ingress_and_workers" {
  command = plan

  assert {
    condition = (
      rhcs_cluster_rosa_hcp.this.private &&
      toset(rhcs_cluster_rosa_hcp.this.aws_subnet_ids) == toset(var.private_subnet_ids) &&
      rhcs_cluster_rosa_hcp.this.replicas == 3 &&
      toset(keys(rhcs_hcp_machine_pool.workers)) == toset(["workers-0", "workers-1", "workers-2"])
    )
    error_message = "A private cluster sends only private subnets, and they count its workers."
  }
}

run "public_cluster_without_public_subnets" {
  command = plan

  variables {
    private = false
  }

  expect_failures = [var.public_subnet_ids]
}

run "invalid_machine_cidr" {
  command = plan

  variables {
    machine_cidr = "2001:db8::/48"
  }

  expect_failures = [var.machine_cidr]
}

run "private_cluster_with_public_subnets" {
  command = plan

  variables {
    public_subnet_ids = ["subnet-aaaaaaaaaaaaaaaaa", "subnet-bbbbbbbbbbbbbbbbb", "subnet-ccccccccccccccccc"]
  }

  expect_failures = [var.public_subnet_ids]
}

run "public_cluster_with_overlapping_tiers" {
  command = plan

  variables {
    private           = false
    public_subnet_ids = ["subnet-11111111111111111", "subnet-bbbbbbbbbbbbbbbbb", "subnet-ccccccccccccccccc"]
  }

  expect_failures = [var.public_subnet_ids]
}

run "pools_keep_their_version_without_the_input" {
  command = plan

  variables {
    upgrade_acknowledgements_for = "4.22"
  }

  assert {
    condition     = rhcs_cluster_rosa_hcp.this.upgrade_acknowledgements_for == "4.22"
    error_message = "The acknowledgement goes to the control plane."
  }

  assert {
    condition     = alltrue([for pool in rhcs_hcp_machine_pool.workers : pool.version == null && pool.upgrade_acknowledgements_for == null])
    error_message = "Without worker_openshift_version, no pool gets a version or an acknowledgement."
  }
}

run "an_unquoted_upgrade_acknowledgement_is_refused" {
  command = plan

  variables {
    upgrade_acknowledgements_for = 5.0
  }

  expect_failures = [var.upgrade_acknowledgements_for]
}

run "every_pool_gets_the_worker_version" {
  command = plan

  variables {
    worker_openshift_version     = "4.22.9"
    upgrade_acknowledgements_for = "4.22"
  }

  assert {
    condition     = alltrue([for pool in rhcs_hcp_machine_pool.workers : pool.version == "4.22.9" && pool.upgrade_acknowledgements_for == "4.22"])
    error_message = "Every pool gets the version, and the acknowledgement of that minor version."
  }
}

run "pools_get_no_acknowledgement_of_another_minor_version" {
  command = plan

  variables {
    worker_openshift_version     = "4.22.9"
    upgrade_acknowledgements_for = "4.2"
  }

  assert {
    condition     = alltrue([for pool in rhcs_hcp_machine_pool.workers : pool.version == "4.22.9" && pool.upgrade_acknowledgements_for == null])
    error_message = "An acknowledgement of 4.2 is not one of 4.22."
  }
}

run "worker_version_without_a_patch_number" {
  command = plan

  variables {
    worker_openshift_version = "4.22"
  }

  expect_failures = [var.worker_openshift_version]
}

run "pools_keep_the_subnets_red_hat_gave_them" {
  command = apply

  # Red Hat answers with another order than the list's.
  override_data {
    target = data.rhcs_hcp_machine_pool.born["workers-0"]
    values = { subnet_id = "subnet-22222222222222222" }
  }
  override_data {
    target = data.rhcs_hcp_machine_pool.born["workers-1"]
    values = { subnet_id = "subnet-33333333333333333" }
  }
  override_data {
    target = data.rhcs_hcp_machine_pool.born["workers-2"]
    values = { subnet_id = "subnet-11111111111111111" }
  }

  assert {
    condition = { for name, pool in rhcs_hcp_machine_pool.workers : name => pool.subnet_id } == {
      "workers-0" = "subnet-22222222222222222"
      "workers-1" = "subnet-33333333333333333"
      "workers-2" = "subnet-11111111111111111"
    }
    error_message = "Each pool must keep the subnet it was born in; the order of the list does not decide it."
  }
}

run "verify_learns_the_number_of_workers" {
  command = plan

  variables {
    workers_per_zone = 2
  }

  assert {
    condition     = output.workers == 6
    error_message = "Verify waits for as many workers as all pools together ask for: two in each of three zones."
  }
}

run "sign_in_by_password_is_the_default" {
  command = plan

  assert {
    condition = (
      rhcs_cluster_rosa_hcp.this.create_admin_user == true &&
      rhcs_cluster_rosa_hcp.this.external_auth_providers_enabled == null &&
      length(rhcs_external_auth_provider.this) == 0 && output.sign_in == null
    )
    error_message = "Without sign_in, the cluster has its administrator and no outside issuer."
  }
}

run "sign_in_by_outside_issuer" {
  command = plan

  variables {
    sign_in = {
      issuer    = "https://gitlab.example.com"
      pipeline  = "project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true"
      audiences = ["people"]
      issuer_ca = <<-EOT
        -----BEGIN CERTIFICATE-----
        MIIBqjCCAVGgAwIBAgIURpXWLuoHA1GAfE4fBaoGLZhuUEswCgYIKoZIzj0EAwIw
        KjEoMCYGA1UEAwwfQW4gYXV0aG9yaXR5IGZvciB0aGlzIHRlc3Qgb25seTAgFw0y
        NjEyMjUxOTMyNTdaGA8yMTI2MTIwMTE5MzI1N1owKjEoMCYGA1UEAwwfQW4gYXV0
        aG9yaXR5IGZvciB0aGlzIHRlc3Qgb25seTBZMBMGByqGSM49AgEGCCqGSM49AwEH
        A0IABGeqO7iJAeVjkFGjr/8hP6xvMAn0uESJ0LLOd4/kuelyw/AqmqeCziiVRmwg
        0AI9g1gjhhPz/t5vWFk66C848iyjUzBRMB0GA1UdDgQWBBTpWEMcbEGu3duJjMC/
        WbrJlBefNDAfBgNVHSMEGDAWgBTpWEMcbEGu3duJjMC/WbrJlBefNDAPBgNVHRMB
        Af8EBTADAQH/MAoGCCqGSM49BAMCA0cAMEQCIA6WluqSTdjwynV8fd3MAQ1vKySM
        DEJLEcFSco2JnYY5AiAdU+jGUVc63Aj9FsFUxEFIKiRBWhmB+pu/ACf8BU+wIA==
        -----END CERTIFICATE-----
      EOT
    }
  }

  assert {
    condition = (
      rhcs_external_auth_provider.this[0].issuer_url == "https://gitlab.example.com" &&
      rhcs_external_auth_provider.this[0].claim_mapping_groups_claim == "no_groups"
    )
    error_message = "The cluster asks the issuer from the file, and takes no groups from its tokens. Null would mean the claim \"groups\"."
  }

  assert {
    condition = output.sign_in == {
      pipeline_user = "https://gitlab.example.com#project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true"
      first_admin   = 1
    }
    error_message = "scripts/first-admin.sh reads the job's name on the cluster, which is the issuer, a # and the exact subject, and a number."
  }

  assert {
    condition     = length(aws_secretsmanager_secret_version.admin) == 0
    error_message = "With sign_in, Terraform stores nothing: scripts/first-admin.sh does."
  }

  assert {
    condition     = aws_secretsmanager_secret.admin.tags["sign_in"] == "own-token"
    error_message = "The plan role's policy leaves out secrets with this tag."
  }

  assert {
    condition = (
      rhcs_cluster_rosa_hcp.this.create_admin_user == false &&
      rhcs_cluster_rosa_hcp.this.external_auth_providers_enabled == true
    )
    error_message = "With sign_in, no administrator with a password is made."
  }

  assert {
    condition = (
      rhcs_external_auth_provider.this[0].issuer_audiences == toset(["urn:rosa-cluster:demo", "no-web-console", "people"]) &&
      rhcs_external_auth_provider.this[0].claim_mapping_username_claim == "sub" &&
      startswith(rhcs_external_auth_provider.this[0].issuer_ca, "-----BEGIN CERTIFICATE-----")
    )
    error_message = "The cluster accepts tokens that were made for it, and names their holder by sub."
  }

  assert {
    condition = (
      rhcs_external_auth_provider.this[0].console_client_id == "no-web-console" &&
      rhcs_external_auth_provider.this[0].console_client_secret == "no-web-console"
    )
    error_message = "The web console needs a client to start, and OpenShift's upgrades need a console that runs."
  }
}

run "sign_in_of_the_pipeline_alone" {
  command = plan

  variables {
    sign_in = {
      issuer          = "https://gitlab.example.com"
      pipeline        = "project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true"
      required_claims = { project_id = "42", ref_protected = "true" }
    }
  }

  assert {
    condition     = rhcs_external_auth_provider.this[0].claim_validation_rule == tolist(["project_id:42", "ref_protected:true"])
    error_message = "The cluster must refuse the token of any other project and of an unprotected branch."
  }
}

run "sign_in_of_the_pipeline_on_github" {
  command = plan

  variables {
    sign_in = {
      issuer   = "https://token.actions.githubusercontent.com"
      pipeline = "repo:platform@1/clusters@42:ref:refs/heads/main:workflow_ref:platform/clusters/.github/workflows/apply.yml@refs/heads/main"
      required_claims = {
        repository_id    = "42"
        job_workflow_ref = "platform/clusters/.github/workflows/cluster-access.yml@refs/heads/main"
      }
    }
  }

  assert {
    condition = rhcs_external_auth_provider.this[0].claim_validation_rule == tolist([
      "job_workflow_ref:platform/clusters/.github/workflows/cluster-access.yml@refs/heads/main", "repository_id:42"
    ])
    error_message = "The cluster must refuse every other repository on GitHub, and every other workflow file of this one."
  }
}

run "sign_in_on_github_needs_the_repository" {
  command = plan

  variables {
    sign_in = {
      issuer          = "https://token.actions.githubusercontent.com"
      pipeline        = "repo:platform/clusters:ref:refs/heads/main:workflow_ref:platform/clusters/.github/workflows/apply.yml@refs/heads/main"
      required_claims = { ref_protected = "true" }
    }
  }

  expect_failures = [var.sign_in]
}

run "sign_in_on_gitlab_com_needs_the_project" {
  command = plan

  variables {
    sign_in = {
      issuer          = "https://gitlab.com"
      pipeline        = "project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true"
      required_claims = { ref_protected = "true" }
    }
  }

  expect_failures = [var.sign_in]
}

run "sign_in_of_the_pipeline_alone_needs_the_project" {
  command = plan

  variables {
    sign_in = {
      issuer          = "https://gitlab.example.com"
      pipeline        = "project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true"
      required_claims = { ref_protected = "true" }
    }
  }

  expect_failures = [var.sign_in]
}

run "sign_in_on_github_needs_the_workflow" {
  command = plan

  variables {
    sign_in = {
      issuer          = "https://token.actions.githubusercontent.com"
      pipeline        = "repo:platform/clusters:ref:refs/heads/main"
      required_claims = { repository_id = "42" }
    }
  }

  expect_failures = [var.sign_in]
}

run "sign_in_refuses_a_pattern" {
  command = plan

  variables {
    sign_in = {
      issuer   = "https://gitlab.example.com"
      pipeline = "project_path:platform/*:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  expect_failures = [var.sign_in]
}

run "sign_in_refuses_a_branch_that_may_be_unprotected" {
  command = plan

  variables {
    sign_in = {
      issuer   = "https://gitlab.example.com"
      pipeline = "project_path:platform/clusters:ref_type:branch:ref:main"
    }
  }

  expect_failures = [var.sign_in]
}

run "sign_in_refuses_an_issuer_with_a_slash_at_the_end" {
  command = plan

  variables {
    sign_in = {
      issuer   = "https://gitlab.example.com/"
      pipeline = "project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  expect_failures = [var.sign_in]
}

run "sign_in_refuses_an_issuer_without_tls" {
  command = plan

  variables {
    sign_in = {
      issuer   = "http://gitlab.example.com"
      pipeline = "project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  expect_failures = [var.sign_in]
}

run "sign_in_refuses_an_audience_of_the_aws_roles" {
  command = plan

  variables {
    sign_in = {
      issuer    = "https://gitlab.example.com"
      pipeline  = "project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true"
      audiences = ["urn:cluster-lifecycle:plan"]
    }
  }

  expect_failures = [var.sign_in]
}

# A cluster's file is first read by its plan, so these checks are all that stands between a value that
# somebody forgot to replace and a create that stops half way, or a cluster with the wrong one.
run "values_left_from_the_example" {
  command = plan

  variables {
    region              = "<region>"
    availability_zones  = ["<region>a", "<region>b", "<region>c"]
    private_subnet_ids  = ["<private-subnet-a>", "<private-subnet-b>", "<private-subnet-c>"]
    account_role_prefix = "<account-role-prefix>"
    creator_arn         = "<arn-of-the-deploy-role>"
    openshift_version   = "<openshift-version>"
    channel             = "stable-<minor>"
    tags                = { "cost-center" = "<cost-center>" }
  }

  expect_failures = [
    var.region, var.private_subnet_ids, var.account_role_prefix, var.creator_arn,
    var.openshift_version, var.channel, var.tags,
  ]
}

run "two_subnets_for_three_zones" {
  command = plan

  variables {
    private_subnet_ids = ["subnet-11111111111111111", "subnet-22222222222222222"]
  }

  expect_failures = [var.availability_zones]
}

run "zones_of_another_region" {
  command = plan

  variables {
    region = "eu-west-1"
  }

  expect_failures = [var.availability_zones]
}

run "public_subnets_left_from_the_example" {
  command = plan

  variables {
    private           = false
    public_subnet_ids = ["<public-subnet-a>", "<public-subnet-b>", "<public-subnet-c>"]
  }

  expect_failures = [var.public_subnet_ids]
}
