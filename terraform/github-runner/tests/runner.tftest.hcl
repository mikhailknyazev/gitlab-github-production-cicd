# Offline tests of the starter: who gets a machine, where it stands and what its role may do.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/cluster-access-machine" }
  }
  mock_resource "aws_security_group" {
    defaults = { id = "sg-0example" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-central-1:111122223333:log-group:/aws/codebuild/cluster-access" }
  }
}

variables {
  region       = "eu-central-1"
  repository   = "example-org/rosa-clusters"
  deployer_ids = ["1001", "1002"]
  vpc_id       = "vpc-0example"
  subnet_ids   = ["subnet-0a", "subnet-0b"]
}

run "a_machine_only_for_the_right_job" {
  assert {
    condition = { for f in one(aws_codebuild_webhook.waiting_job.filter_group).filter : f.type => f.pattern } == {
      EVENT            = "WORKFLOW_JOB_QUEUED"
      ACTOR_ACCOUNT_ID = "^(1001|1002)$"
      WORKFLOW_NAME    = "^apply$"
    }
    error_message = "The three filters stand in one group, so that every one of them must match."
  }
  assert {
    condition     = alltrue([for f in one(aws_codebuild_webhook.waiting_job.filter_group).filter : f.exclude_matched_pattern != true])
    error_message = "No filter is turned round: each names what may start a machine."
  }
  assert {
    condition     = one(aws_codebuild_project.machine.source).type == "GITHUB" && one(aws_codebuild_project.machine.source).location == "https://github.com/example-org/rosa-clusters.git"
    error_message = "The webhook belongs to the one repository that the variable names."
  }
}

run "a_small_machine_with_an_end" {
  assert {
    condition     = one(aws_codebuild_project.machine.environment).privileged_mode == false
    error_message = "The container gets no privileged mode."
  }
  assert {
    condition     = one(aws_codebuild_project.machine.environment).compute_type == "BUILD_GENERAL1_SMALL"
    error_message = "The project's own machine is the smallest one."
  }
  assert {
    condition     = aws_codebuild_project.machine.build_timeout > 100 && aws_codebuild_project.machine.build_timeout <= 120
    error_message = "The machine outlasts the 100 minutes of the bootstrap job, and ends soon after them."
  }
  assert {
    condition     = aws_codebuild_project.machine.concurrent_build_limit == 4
    error_message = "The project has a limit for machines at the same time."
  }
  assert {
    condition     = try(jsonencode(yamldecode(one(aws_codebuild_project.machine.source).buildspec).phases), "") == jsonencode({ build = { commands = ["echo 'This project only runs waiting GitHub jobs.'"] } })
    error_message = "The buildspec stands in the project, not in the repository, and does nothing."
  }
  assert {
    condition     = aws_cloudwatch_log_group.machine.retention_in_days == 30
    error_message = "The log has an end."
  }
}

run "the_role_reads_no_secret_and_no_state" {
  assert {
    condition = alltrue([
      for action in flatten([for s in data.aws_iam_policy_document.machine.statement : tolist(s.actions)]) :
      can(regex("^(logs:(CreateLogStream|PutLogEvents)|ec2:(Describe[A-Za-z]+|CreateNetworkInterface|DeleteNetworkInterface|CreateNetworkInterfacePermission))$", action))
    ])
    error_message = "A job on the machine can use the service role. It may write its log and connect to the network, and nothing else."
  }
  assert {
    condition = jsonencode({ for s in data.aws_iam_policy_document.machine.statement : s.sid => sort(tolist(s.resources)) }) == jsonencode({
      Log                      = ["arn:aws:logs:eu-central-1:${data.aws_caller_identity.current.account_id}:log-group:/aws/codebuild/cluster-access:*"]
      DeleteInterface          = ["*"]
      LendInterfaceToCodeBuild = ["arn:aws:ec2:eu-central-1:${data.aws_caller_identity.current.account_id}:network-interface/*"]
      ReadNetwork              = ["*"]
      CreateInterface = [
        "arn:aws:ec2:eu-central-1:${data.aws_caller_identity.current.account_id}:network-interface/*",
        "arn:aws:ec2:eu-central-1:${data.aws_caller_identity.current.account_id}:security-group/sg-0example",
        "arn:aws:ec2:eu-central-1:${data.aws_caller_identity.current.account_id}:subnet/subnet-0a",
        "arn:aws:ec2:eu-central-1:${data.aws_caller_identity.current.account_id}:subnet/subnet-0b",
      ]
    })
    error_message = "Each right names its own log, subnets and security group. Only the reads of the network and the delete, which has a condition, may name every resource."
  }
  assert {
    condition = join("\n", sort(flatten([
      for s in data.aws_iam_policy_document.machine.statement : [
        for c in s.condition : "${s.sid}: ${c.test} ${c.variable} ${join(" ", sort(tolist(c.values)))}"
      ]
      ]))) == join("\n", [
      "DeleteInterface: ArnEqualsIfExists ec2:Subnet arn:aws:ec2:eu-central-1:${data.aws_caller_identity.current.account_id}:subnet/subnet-0a arn:aws:ec2:eu-central-1:${data.aws_caller_identity.current.account_id}:subnet/subnet-0b",
      "LendInterfaceToCodeBuild: ArnEquals ec2:Subnet arn:aws:ec2:eu-central-1:${data.aws_caller_identity.current.account_id}:subnet/subnet-0a arn:aws:ec2:eu-central-1:${data.aws_caller_identity.current.account_id}:subnet/subnet-0b",
      "LendInterfaceToCodeBuild: StringEquals ec2:AuthorizedService codebuild.amazonaws.com",
    ])
    error_message = "Interfaces are deleted and lent only in the named subnets, and lent only to CodeBuild."
  }
}

run "only_this_project_takes_the_role" {
  assert {
    condition = flatten([
      for s in data.aws_iam_policy_document.trust.statement : concat(
        [for p in s.principals : "${p.type} ${join(" ", p.identifiers)}"],
        [for c in s.condition : "${c.test} ${c.variable} ${join(" ", c.values)}"],
      )
    ]) == ["Service codebuild.amazonaws.com", "ArnEquals aws:SourceArn arn:aws:codebuild:eu-central-1:${data.aws_caller_identity.current.account_id}:project/cluster-access"]
    error_message = "Only CodeBuild takes the role, and only for this project."
  }
  assert {
    condition     = aws_codebuild_project.machine.service_role == "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/cluster-access-machine"
    error_message = "The project uses the narrow role of this folder."
  }
}

run "nobody_calls_the_machine" {
  assert {
    condition     = aws_vpc_security_group_egress_rule.https.ip_protocol == "tcp" && aws_vpc_security_group_egress_rule.https.from_port == 443 && aws_vpc_security_group_egress_rule.https.to_port == 443
    error_message = "The machine goes out on 443 only."
  }
  assert {
    condition = try(
      one(aws_codebuild_project.machine.vpc_config).vpc_id == "vpc-0example" &&
      join(" ", sort(tolist(one(aws_codebuild_project.machine.vpc_config).subnets))) == "subnet-0a subnet-0b" &&
    join(" ", tolist(one(aws_codebuild_project.machine.vpc_config).security_group_ids)) == "sg-0example", false)
    error_message = "The machine stands in the named subnets, with the security group of this folder and no other."
  }
  # A test cannot ask for a resource that nobody expected. So the file itself is read: a rule for
  # traffic that comes in, or one more policy on the role, would be a new name in this list.
  assert {
    condition = aws_security_group.machine.vpc_id == "vpc-0example" && join(" ", sort([for r in regexall("(?m)^resource \"([a-z0-9_]+)\"", file("main.tf")) : r[0]])) == join(" ", [
      "aws_cloudwatch_log_group", "aws_codebuild_project", "aws_codebuild_webhook", "aws_iam_role",
      "aws_iam_role_policy", "aws_security_group", "aws_vpc_security_group_egress_rule",
    ])
    error_message = "The folder makes these seven things. Read each new one, then add it here."
  }
  assert {
    condition     = length(aws_security_group.machine.ingress) == 0 && length(aws_security_group.machine.egress) == 0
    error_message = "The security group holds no rule inside itself. The one way out is a resource of its own."
  }
}

run "a_name_instead_of_an_id_is_refused" {
  command = plan
  variables { deployer_ids = ["some-name"] }
  expect_failures = [var.deployer_ids]
}

run "an_id_with_something_around_it_is_refused" {
  command = plan
  variables { deployer_ids = ["1001", "1002|.*"] }
  expect_failures = [var.deployer_ids]
}

run "an_address_instead_of_a_repository_is_refused" {
  command = plan
  variables { repository = "https://github.com/example-org/rosa-clusters" }
  expect_failures = [var.repository]
}

run "no_subnet_is_refused" {
  command = plan
  variables { subnet_ids = [] }
  expect_failures = [var.subnet_ids]
}

run "a_wrong_project_name_is_refused" {
  command = plan
  variables { name = "Cluster_Access" }
  expect_failures = [var.name]
}

run "an_empty_list_is_refused" {
  command = plan
  variables { deployer_ids = [] }
  expect_failures = [var.deployer_ids]
}
