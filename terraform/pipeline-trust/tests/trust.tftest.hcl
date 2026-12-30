# Purpose: prove, with no credentials, who may take each role and what the roles are limited to.
# The AWS provider is replaced by a stand-in, so nothing is read from or written to an account.
# Common failure: testing only that a pipeline can sign in. The tests that matter show who cannot.

mock_provider "aws" {
  # Use the stand-in values while planning, so every test below stays a plan.
  override_during = plan

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
    }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = {
      arn = "arn:aws:secretsmanager:REGION:111122223333:secret:red-hat-abcdef"
    }
  }
  mock_data "aws_iam_openid_connect_provider" {
    defaults = {
      client_id_list = ["sts.amazonaws.com", "urn:cluster-lifecycle:deploy", "urn:cluster-lifecycle:access", "urn:cluster-lifecycle:plan"]
    }
  }
  mock_resource "aws_iam_openid_connect_provider" {
    defaults = {
      arn = "arn:aws:iam::111122223333:oidc-provider/forge"
    }
  }
  # The stand-in cannot render a policy, so it returns an empty one. The tests read the statements
  # that the configuration declares, not this text.
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

override_data {
  target = data.aws_secretsmanager_secret.red_hat["plan"]
  values = { arn = "arn:aws:secretsmanager:REGION:111122223333:secret:red-hat-plan-abcdef" }
}

override_data {
  target = data.aws_secretsmanager_secret.red_hat["deploy"]
  values = { arn = "arn:aws:secretsmanager:REGION:111122223333:secret:red-hat-deploy-abcdef" }
}

variables {
  region                     = "REGION"
  cluster_names              = ["demo"]
  state_bucket               = "state-bucket"
  red_hat_plan_secret_name   = "red-hat-plan"
  red_hat_deploy_secret_name = "red-hat-deploy"
  account_role_prefix        = "managed"
}

run "github_trust_is_exact" {
  command = plan

  variables {
    github = {
      repo_claim = "octo-org@1/octo-repo@2"
      repository = "octo-org/octo-repo"
    }
  }

  assert {
    condition = one([
      for c in data.aws_iam_policy_document.trust["plan"].statement[0].condition : c.values
      if c.variable == "token.actions.githubusercontent.com:sub"
      ]) == tolist([
      "repo:octo-org@1/octo-repo@2:ref:refs/heads/main:workflow_ref:octo-org/octo-repo/.github/workflows/plan.yml@refs/heads/main",
    ])
    error_message = "The plan role must trust the plan workflow on main and nothing else."
  }

  assert {
    condition = one([
      for c in data.aws_iam_policy_document.trust["deploy"].statement[0].condition : c.values
      if c.variable == "token.actions.githubusercontent.com:sub"
      ]) == tolist([
      "repo:octo-org@1/octo-repo@2:ref:refs/heads/main:workflow_ref:octo-org/octo-repo/.github/workflows/apply.yml@refs/heads/main",
      "repo:octo-org@1/octo-repo@2:ref:refs/heads/main:workflow_ref:octo-org/octo-repo/.github/workflows/destroy.yml@refs/heads/main",
    ])
    error_message = "The deploy role must trust the apply and destroy workflows on main and nothing else."
  }

  assert {
    condition = one([
      for c in data.aws_iam_policy_document.trust["access"].statement[0].condition : c.values
      if c.variable == "token.actions.githubusercontent.com:sub"
      ]) == tolist([
      "repo:octo-org@1/octo-repo@2:ref:refs/heads/main:workflow_ref:octo-org/octo-repo/.github/workflows/apply.yml@refs/heads/main",
    ])
    error_message = "The access role must trust the apply workflow on main, whose bootstrap and verify jobs use it, and nothing else."
  }

  assert {
    condition = one([
      for c in data.aws_iam_policy_document.trust["deploy"].statement[0].condition : c.values
      if c.variable == "token.actions.githubusercontent.com:aud"
    ]) == tolist(["urn:cluster-lifecycle:deploy"])
    error_message = "The deploy role must accept the deploy audience only."
  }

  assert {
    condition = alltrue([
      for role, files in { access = ["cluster-access.yml"], deploy = ["apply.yml", "destroy.yml"] } : one([
        for c in data.aws_iam_policy_document.trust[role].statement[0].condition : toset(c.values)
        if c.variable == "token.actions.githubusercontent.com:job_workflow_ref" && c.test == "StringEquals"
      ]) == toset([for file in files : "octo-org/octo-repo/.github/workflows/${file}@refs/heads/main"])
    ])
    error_message = "Access and deploy must require their exact job workflows on main."
  }

  assert {
    condition = alltrue(flatten([
      for role in ["plan", "deploy", "access"] : [
        for c in data.aws_iam_policy_document.trust[role].statement[0].condition : c.test == "StringEquals"
        if c.variable != "token.actions.githubusercontent.com:job_workflow_ref"
      ]
    ]))
    error_message = "Audience and subject comparisons must be exact matches."
  }

  assert {
    condition     = length(data.aws_iam_policy_document.trust["plan"].statement) == 1
    error_message = "With GitHub alone there must be exactly one trust statement."
  }
}

run "gitlab_trust_is_exact" {
  command = plan

  variables {
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  assert {
    condition = {
      for c in data.aws_iam_policy_document.trust["plan"].statement[0].condition : c.variable => c.values
      } == {
      "gitlab.example.com:aud" = tolist(["urn:cluster-lifecycle:plan"])
      "gitlab.example.com:sub" = tolist(["project_path:group/project:ref_type:branch:ref:main:ref_protected:true"])
    }
    error_message = "The plan role must trust one audience and one subject of the GitLab instance."
  }

  assert {
    condition = alltrue([
      for role, subject in {
        plan   = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
        access = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
        deploy = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true:deployment_tier:production"
        } : toset([
          for c in data.aws_iam_policy_document.trust[role].statement[0].condition : one(c.values)
          if c.variable == "gitlab.example.com:sub" && c.test == "StringEquals"
      ]) == toset([subject])
    ])
    error_message = "All GitLab roles must require the protected ref. Only deploy also requires the production tier."
  }

  assert {
    condition     = aws_iam_openid_connect_provider.forge[0].url == "https://gitlab.example.com"
    error_message = "The identity provider must be the instance's own address."
  }
}

run "gitlab_com_also_checks_the_projects_number" {
  command = plan

  variables {
    gitlab = {
      host       = "gitlab.com"
      subject    = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
      project_id = "42"
    }
  }

  assert {
    condition = alltrue([
      for role in ["plan", "deploy", "access"] : [
        for c in data.aws_iam_policy_document.trust[role].statement[0].condition : c.values
        if c.variable == "gitlab.com:project_id" && c.test == "StringEquals"
      ] == [tolist(["42"])]
    ])
    error_message = "On gitlab.com, each role must also compare the project's number."
  }
}

run "gitlab_com_without_the_projects_number_is_refused" {
  command = plan

  variables {
    gitlab = {
      host    = "gitlab.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  expect_failures = [var.gitlab]
}

run "a_projects_number_on_a_server_of_your_own_is_refused" {
  command = plan

  variables {
    gitlab = {
      host       = "gitlab.example.com"
      subject    = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
      project_id = "42"
    }
  }

  expect_failures = [var.gitlab]
}

run "a_wildcard_subject_is_refused" {
  command = plan

  variables {
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/*:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  expect_failures = [var.gitlab]
}

run "an_unprotected_subject_is_refused" {
  command = plan

  variables {
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:false"
    }
  }

  expect_failures = [var.gitlab]
}

run "a_subject_without_ref_protection_is_refused" {
  command = plan

  variables {
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main"
    }
  }

  expect_failures = [var.gitlab]
}

run "no_forge_is_refused" {
  command = plan

  expect_failures = [var.gitlab]
}

# One forge per set of roles. With both, a job of one forge could save a plan that the other
# forge's apply would use.
run "two_forges_are_refused" {
  command = plan

  variables {
    github = {
      repo_claim = "octo-org/octo-repo"
      repository = "octo-org/octo-repo"
    }
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  expect_failures = [var.gitlab]
}

run "an_existing_identity_provider_is_used_not_created" {
  command = plan

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/gitlab.example.com"
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  assert {
    condition     = length(aws_iam_openid_connect_provider.forge) == 0
    error_message = "With an existing provider, no second one may be created for the same issuer."
  }

  assert {
    condition     = one(one(data.aws_iam_policy_document.trust["plan"].statement).principals).identifiers == toset(["arn:aws:iam::111122223333:oidc-provider/gitlab.example.com"])
    error_message = "The roles must trust the existing provider."
  }

  assert {
    condition     = contains(one(data.aws_iam_policy_document.never.statement).resources, "arn:aws:iam::111122223333:oidc-provider/gitlab.example.com")
    error_message = "The explicit refusal must cover the existing provider as well."
  }
}

run "an_existing_identity_provider_with_only_the_default_audience_is_refused" {
  command = plan

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/gitlab.example.com"
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  override_data {
    target = data.aws_iam_openid_connect_provider.existing[0]
    values = { client_id_list = ["sts.amazonaws.com"] }
  }

  expect_failures = [data.aws_iam_openid_connect_provider.existing[0]]
}

run "an_existing_identity_provider_for_another_issuer_is_refused" {
  command = plan

  variables {
    oidc_provider_arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  expect_failures = [var.oidc_provider_arn]
}

run "an_existing_identity_provider_in_another_account_is_refused" {
  command = plan

  variables {
    oidc_provider_arn = "arn:aws:iam::444455556666:oidc-provider/gitlab.example.com"
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  expect_failures = [var.oidc_provider_arn]
}

run "the_role_set_name_is_part_of_the_saved_plan_prefix" {
  command = plan

  variables {
    name = "another-set"
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  assert {
    condition     = local.saved_plans == ["arn:aws:s3:::state-bucket/plans/another-set/demo/*"]
    error_message = "Roles from two sets must use different saved plan prefixes, even for the same cluster."
  }
}

run "the_deploy_role_checks_the_aggregate_inline_policy_limit" {
  command = plan

  variables {
    cluster_names = ["demo", "demo-a", "demo-b", "demo-c"]
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  override_data {
    target = data.aws_iam_policy_document.write
    values = {
      json = jsonencode({ Statement = [{ Resource = [for i in range(128) : "arn:aws:iam::111122223333:role/a-long-operator-resource-name-for-cluster-example-${i}"] }] })
    }
  }

  expect_failures = [aws_iam_role.this["deploy"]]
}

run "roles_are_limited" {
  command = plan

  variables {
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  assert {
    condition     = aws_iam_role.this["plan"].max_session_duration == 3600 && aws_iam_role.this["deploy"].max_session_duration == 10800 && aws_iam_role.this["access"].max_session_duration == 7200
    error_message = "Plan sessions last one hour at most, deploy sessions three, access sessions two."
  }

  assert {
    condition     = aws_iam_role_policy.write.role == "cluster-lifecycle-deploy"
    error_message = "Only the deploy role may carry the write policy."
  }

  assert {
    condition = local.operator_roles == [
      "arn:aws:iam::111122223333:role/demo-openshift-image-registry-installer-cloud-credentials",
      "arn:aws:iam::111122223333:role/demo-openshift-ingress-operator-cloud-credentials",
      "arn:aws:iam::111122223333:role/demo-openshift-cluster-csi-drivers-ebs-cloud-credentials",
      "arn:aws:iam::111122223333:role/demo-openshift-cloud-network-config-controller-cloud-credentials",
      "arn:aws:iam::111122223333:role/demo-kube-system-kube-controller-manager",
      "arn:aws:iam::111122223333:role/demo-kube-system-capa-controller-manager",
      "arn:aws:iam::111122223333:role/demo-kube-system-control-plane-operator",
      "arn:aws:iam::111122223333:role/demo-kube-system-kms-provider",
    ]
    error_message = "The operator roles must be the eight exact names of the listed cluster."
  }

  assert {
    condition     = local.state_objects == ["arn:aws:s3:::state-bucket/clusters/demo/terraform.tfstate"] && local.saved_plans == ["arn:aws:s3:::state-bucket/plans/cluster-lifecycle/demo/*"]
    error_message = "State and saved plans must be those of the listed clusters only."
  }

  # No allow statement of either role may name a role by pattern, apart from the read of the
  # account-wide roles, and none may name every role.
  assert {
    condition = alltrue(flatten([
      for doc in [data.aws_iam_policy_document.write, data.aws_iam_policy_document.plan_only, data.aws_iam_policy_document.deploy_reads, data.aws_iam_policy_document.access] : [
        for s in doc.statement : [for r in s.resources : !can(regex(":role/.*[*?]", r))] if s.effect != "Deny"
      ]
    ]))
    error_message = "A role that may be changed must be named in full."
  }

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.write.statement : toset(s.resources) == toset(local.operator_roles)
      if s.effect != "Deny" && anytrue([for a in s.actions : can(regex("^iam:.*Role", a))])
    ])
    error_message = "Every action on a role must be limited to the eight operator roles."
  }

  assert {
    condition = jsonencode([
      for s in data.aws_iam_policy_document.write.statement : [s.effect, sort(s.actions), sort(s.resources), one(s.condition).test, one(s.condition).variable, one(s.condition).values]
      if s.sid == "AttachNothingButTheOperatorPolicies"
      ]) == jsonencode([[
        "Deny", ["iam:AttachRolePolicy", "iam:DetachRolePolicy"], ["arn:aws:iam::111122223333:role/*"], "ArnNotEquals", "iam:PolicyARN",
        [
          "arn:aws:iam::aws:policy/service-role/ROSAImageRegistryOperatorPolicy",
          "arn:aws:iam::aws:policy/service-role/ROSAIngressOperatorPolicy",
          "arn:aws:iam::aws:policy/service-role/ROSAAmazonEBSCSIDriverOperatorPolicy",
          "arn:aws:iam::aws:policy/service-role/ROSACloudNetworkConfigOperatorPolicy",
          "arn:aws:iam::aws:policy/service-role/ROSAKubeControllerPolicy",
          "arn:aws:iam::aws:policy/service-role/ROSANodePoolManagementPolicy",
          "arn:aws:iam::aws:policy/service-role/ROSAControlPlaneOperatorPolicy",
          "arn:aws:iam::aws:policy/service-role/ROSAKMSProviderPolicy",
        ],
    ]])
    error_message = "Attaching must be refused, on every role, for every policy except the eight operator policies."
  }

  # The cluster's identity provider cannot be named in advance, so each statement that allows
  # anything on one must be limited to Red Hat's issuer host and carry a condition on the tag
  # "cluster", with the right one of the two tag keys.
  assert {
    condition = jsonencode({
      for s in data.aws_iam_policy_document.write.statement : s.sid => [sort(s.resources), one(s.condition).test, one(s.condition).variable, one(s.condition).values]
      if s.effect != "Deny" && anytrue([for r in s.resources : can(regex(":oidc-provider/", r))])
      }) == jsonencode({
      CreateClusterIdentityProviders = [["arn:aws:iam::111122223333:oidc-provider/oidc.op1.openshiftapps.com/*"], "StringEquals", "aws:RequestTag/cluster", ["demo"]]
      ManageClusterIdentityProviders = [["arn:aws:iam::111122223333:oidc-provider/oidc.op1.openshiftapps.com/*"], "StringEquals", "aws:ResourceTag/cluster", ["demo"]]
    })
    error_message = "An identity provider for Red Hat's host may be created only with the tag of a listed cluster, and changed or deleted only while it carries that tag."
  }

  assert {
    condition = one([
      for s in data.aws_iam_policy_document.write.statement : s.actions if s.sid == "CreateClusterIdentityProviders"
    ]) == toset(["iam:CreateOpenIDConnectProvider", "iam:TagOpenIDConnectProvider"])
    error_message = "The statement judged by the request's tag must hold the create action and the tagging that a create with tags needs, and nothing else."
  }

  # Tagging by the request's tag could otherwise move another cluster's provider onto the list.
  assert {
    condition = jsonencode([
      for s in data.aws_iam_policy_document.write.statement : [s.effect, sort(s.actions), sort(s.resources), [for c in s.condition : [c.test, c.variable, c.values]]]
      if s.sid == "NeverMoveAClusterTag"
      ]) == jsonencode([[
        "Deny", ["iam:TagOpenIDConnectProvider", "iam:UntagOpenIDConnectProvider"], ["arn:aws:iam::111122223333:oidc-provider/*"],
        [
          ["ForAnyValue:StringEqualsIgnoreCase", "aws:TagKeys", ["cluster"]],
          ["Null", "aws:ResourceTag/cluster", ["false"]],
          ["StringNotEquals", "aws:ResourceTag/cluster", ["demo"]],
        ],
    ]])
    error_message = "Refuse edits of a provider's existing foreign cluster tag without refusing create-time authorization for listed clusters."
  }

  assert {
    condition = jsonencode([
      for s in data.aws_iam_policy_document.write.statement : [s.effect, sort(s.actions), sort(s.resources), [for c in s.condition : [c.test, c.variable, c.values]]]
      if s.sid == "NeverRemoveOrSetForeignClusterTag"
      ]) == jsonencode([[
        "Deny", ["iam:TagOpenIDConnectProvider", "iam:UntagOpenIDConnectProvider"], ["arn:aws:iam::111122223333:oidc-provider/*"],
        [
          ["ForAnyValue:StringEqualsIgnoreCase", "aws:TagKeys", ["cluster"]],
          ["StringNotEquals", "aws:RequestTag/cluster", ["demo"]],
        ],
    ]])
    error_message = "Deny removing the cluster tag or setting it to a value outside the role set."
  }

  # The saved plan: only the plan role writes it, only the deploy role reads and removes it.
  assert {
    condition = [
      for s in data.aws_iam_policy_document.plan_only.statement : [s.actions, s.resources] if s.sid == "SavePlans"
    ] == [[toset(["s3:PutObject"]), toset(["arn:aws:s3:::state-bucket/plans/cluster-lifecycle/demo/*"])]]
    error_message = "The plan role may save a plan for a listed cluster, and neither read nor remove one."
  }

  assert {
    condition = [
      for s in data.aws_iam_policy_document.write.statement : [s.actions, s.resources] if s.sid == "FetchAndRemoveSavedPlans"
    ] == [[toset(["s3:DeleteObject", "s3:GetObject"]), toset(["arn:aws:s3:::state-bucket/plans/cluster-lifecycle/demo/*"])]]
    error_message = "The deploy role may fetch and remove a saved plan, and not write one."
  }

  assert {
    condition = alltrue(flatten([
      for doc in [data.aws_iam_policy_document.read, data.aws_iam_policy_document.write, data.aws_iam_policy_document.deploy_reads] :
      [for s in doc.statement : [for r in s.resources : !can(regex("/plans/", r))] if s.sid != "FetchAndRemoveSavedPlans"]
    ]))
    error_message = "No other statement may reach the saved plans."
  }

  assert {
    condition     = aws_iam_role_policy.plan_only.role == "cluster-lifecycle-plan"
    error_message = "Only the plan role may save plans."
  }

  assert {
    condition     = alltrue([for s in data.aws_iam_policy_document.read.statement : alltrue([for a in s.actions : !can(regex("^(iam|secretsmanager):(Create|Delete|Put|Update|Attach|Detach|Tag|Untag)", a))])])
    error_message = "The read policy must hold no action that changes IAM or a secret."
  }

  assert {
    condition = aws_iam_role_policy.deploy_reads.role == "cluster-lifecycle-deploy" && toset(flatten([
      for s in data.aws_iam_policy_document.deploy_reads.statement : tolist(s.actions)
      ])) == toset([
      "secretsmanager:DescribeSecret", "secretsmanager:GetResourcePolicy", "secretsmanager:GetSecretValue", "tag:GetResources", "ec2:DescribeInstances", "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeSecurityGroups", "ec2:DescribeSnapshots", "ec2:DescribeVolumes", "ec2:DescribeVpcEndpoints",
    ])
    error_message = "Only the deploy role gets its additional read actions."
  }

  assert {
    condition     = toset(one(data.aws_iam_policy_document.never.statement).resources) == toset(["arn:aws:iam::111122223333:role/cluster-lifecycle-plan", "arn:aws:iam::111122223333:role/cluster-lifecycle-deploy", "arn:aws:iam::111122223333:role/cluster-lifecycle-access", "arn:aws:iam::111122223333:oidc-provider/forge"])
    error_message = "The explicit refusal must cover the three roles and the forge's identity provider."
  }

  assert {
    condition = alltrue([
      for role, docs in {
        plan   = [data.aws_iam_policy_document.read.statement, data.aws_iam_policy_document.plan_only.statement, data.aws_iam_policy_document.never.statement]
        deploy = [data.aws_iam_policy_document.read.statement, data.aws_iam_policy_document.deploy_reads.statement, data.aws_iam_policy_document.write.statement, data.aws_iam_policy_document.never.statement]
        access = [data.aws_iam_policy_document.access.statement, data.aws_iam_policy_document.never.statement]
        } : toset(flatten([
          for s in flatten(docs) : [
            for action in s.actions : [
              for resource in s.resources : "${lower(action)} ${resource}"
              # IAM action globs use * and ?, and action names are case-insensitive.
              ] if anytrue([
                for read in ["secretsmanager:getsecretvalue", "secretsmanager:batchgetsecretvalue"] :
                can(regex("^${replace(replace(lower(action), "*", ".*"), "?", ".")}$", read))
            ])
          ] if s.effect != "Deny"
          ])) == toset([
          for resource in concat(
            ["arn:aws:secretsmanager:REGION:111122223333:secret:rosa/demo/admin-??????"],
            role == "access" ? [] : ["arn:aws:secretsmanager:REGION:111122223333:secret:red-hat-${role}-abcdef"]
          ) : "secretsmanager:getsecretvalue ${resource}"
      ])
    ])
    error_message = "Each role may read its approved administrator secrets. Plan and deploy may read only their own Red Hat service-account secret."
  }

  # For the first hours, whoever reads the certificate of a cluster with sign_in is its administrator.
  assert {
    condition = [
      for s in concat(data.aws_iam_policy_document.read.statement, data.aws_iam_policy_document.plan_only.statement) :
      [for c in s.condition : "${c.test} ${c.variable} ${join(",", c.values)}"] if length(setintersection(s.resources, ["arn:aws:secretsmanager:REGION:111122223333:secret:rosa/demo/admin-??????"])) > 0 && contains(s.actions, "secretsmanager:GetSecretValue")
    ] == [["StringNotEquals aws:ResourceTag/sign_in own-token"]]
    error_message = "The plan role must not read the first administrator's certificate."
  }

  # The access role is the one that a runner inside the cluster's network may hold. It reads the
  # cluster's sign-in and nothing else: no lock, no saved plan, no Red Hat credential, no write.
  assert {
    condition     = keys(aws_iam_role_policy.read) == ["deploy", "plan"] && aws_iam_role_policy.access.role == "cluster-lifecycle-access"
    error_message = "The access role must carry its own policy and not the read policy of plan and deploy."
  }

  assert {
    condition = jsonencode([for s in data.aws_iam_policy_document.access.statement : [s.sid, sort(s.actions), sort(s.resources)]]) == jsonencode([
      ["FindState", ["s3:ListBucket"], ["arn:aws:s3:::state-bucket"]],
      ["ReadState", ["s3:GetObject"], ["arn:aws:s3:::state-bucket/clusters/demo/terraform.tfstate"]],
      ["ReadAdministratorSecrets", ["secretsmanager:GetSecretValue"], ["arn:aws:secretsmanager:REGION:111122223333:secret:rosa/demo/admin-??????"]],
    ])
    error_message = "The access role may find and read the listed clusters' state and read their administrator secrets, and nothing more."
  }
}

run "a_secret_arn_cannot_alias_the_viewer_secret" {
  command = plan

  variables {
    red_hat_deploy_secret_name = "arn:aws:secretsmanager:us-east-1:111122223333:secret:red-hat-plan-abcdef"
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  expect_failures = [var.red_hat_deploy_secret_name]
}

run "the_repository_credential_is_one_named_secret" {
  command = plan

  variables {
    gitops_repo_secret_name = "gitops/repository"
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  assert {
    condition = one([
      for s in data.aws_iam_policy_document.access.statement : [s.actions, s.resources]
      if s.sid == "ReadTheRepositoryCredential"
    ]) == [toset(["secretsmanager:GetSecretValue"]), toset(["arn:aws:secretsmanager:REGION:111122223333:secret:red-hat-abcdef"])]
    error_message = "The access role may read the repository credential by its exact ARN, and do nothing else with it."
  }

  assert {
    condition = alltrue(flatten([
      for doc in [data.aws_iam_policy_document.read, data.aws_iam_policy_document.write, data.aws_iam_policy_document.deploy_reads, data.aws_iam_policy_document.plan_only] :
      [for s in doc.statement : s.sid != "ReadTheRepositoryCredential"]
    ]))
    error_message = "Only the access role, used by bootstrap, may read the repository credential."
  }
}

run "a_long_cluster_name_is_cut_as_iam_cuts_it" {
  command = plan

  variables {
    cluster_names = ["a-twenty-letter-name"]
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  assert {
    condition     = local.operator_roles[3] == "arn:aws:iam::111122223333:role/a-twenty-letter-name-openshift-cloud-network-config-controller-c"
    error_message = "A role name is cut to 64 characters, as terraform/cluster/identity.tf cuts it."
  }

  assert {
    condition     = alltrue([for r in local.operator_roles : length(element(split("/", r), 1)) <= 64])
    error_message = "No role name may be longer than 64 characters."
  }
}

run "a_fifth_cluster_is_refused" {
  command = plan

  variables {
    cluster_names = ["one", "two", "three", "four", "five"]
    gitlab = {
      host    = "gitlab.example.com"
      subject = "project_path:group/project:ref_type:branch:ref:main:ref_protected:true"
    }
  }

  expect_failures = [var.cluster_names]
}
