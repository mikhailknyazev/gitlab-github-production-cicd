# The quality gate, step by step

The quality gate, the pipeline for checks, finds mistakes in Terraform code, scripts and policies before the merge. This page explains each check, and the findings that the example accepts, so that you can decide which of these exceptions you keep.

## The quality gate runs without cloud or cluster credentials

Everyone who can push a branch could read a credential in this job, because the gate runs code that nobody has reviewed yet. So `scripts/no-credentials.sh` runs first. It looks for a sign-in to AWS, Red Hat or a cluster in these places, and fails the job if it finds one:

1. **Environment variables** with the usual names, such as `AWS_ACCESS_KEY_ID`, `RHCS_CLIENT_SECRET` and `KUBECONFIG`. It prints only the name of a variable, never its value.
2. **Files** in which the AWS CLI and `kubectl` keep their sign-ins, and the path at which a Kubernetes pod finds its own.
3. **The machine's role:** it asks the AWS CLI who it is, because an EC2 machine can have an AWS role without a variable or a file. Only the answer "no credentials" passes. A network error fails the job.

The script runs at the beginning of the job, and once more after the tools are installed, because the AWS CLI may only be there then. It does not stop connections to the internet, and it can miss a credential. So take these measures as well:

- **Give the machines of your own runners no AWS role** ([running GitLab yourself](../setup/running-gitlab-ce.md)). The script could miss such a role: the AWS CLI can also say "no credentials" when the machine's metadata service, which hands out the role, does not answer for a moment.
- **Keep credentials in AWS,** or at least out of the GitLab groups above this project. CI/CD variables of a group or of the whole server still reach this job. On `main` and at night, that includes protected ones.

## What each step checks

Each step looks for its own kind of mistake, so the step that turns red tells you where to look. `make check` runs all ten, in the order of `scripts/check.sh`, and in the log each one begins with a line `== ...`.

**Step 1, Terraform's format, providers and validation:** `terraform fmt -check`, `terraform init -lockfile=readonly` and `terraform validate` for every *root*, a folder that Terraform applies by itself: the cluster, the pipeline's AWS roles, the state bucket, the billing alarm, and the starter, which gives private clusters on GitHub a machine for each job.

- The lock file holds each provider's version and its checksums for `linux_amd64`, `linux_arm64` and `darwin_arm64`. If one is missing, the step fails and does not change the file, so every upgrade is reviewed.
- RHCS, Red Hat's Terraform provider, is pinned to one version, because the plan gate's list of fixed settings was made for it. The AWS provider has a range of versions and the lock file. Terraform has a range too, and `install-tools.sh` installs one exact version.

**Step 2, Terraform, YAML and GitHub's workflows:** TFLint runs all rules of its Terraform set: unused variables, missing versions, inputs without a type or a description, old syntax. Every finding fails, also a notice. One rule is switched off, and the file says why:

```hcl
# In full: .tflint.hcl
# Purpose: TFLint's own Terraform rules, all of them, as part of the quality gate.
# Common failure: linting with the default preset only, or failing on errors alone. Here every rule
# of the bundled Terraform ruleset runs, and any finding fails, a notice as much as an error.
plugin "terraform" {
  enabled = true
  preset  = "all"
}

# The five folders are root configurations, not modules for reuse: each keeps its few inputs and
# outputs beside the resources they serve, which this rule would move into separate files.
rule "terraform_standard_module_structure" {
  enabled = false
}
```

The step also reads every YAML file, so that a syntax error shows up before the push. [actionlint](https://github.com/rhysd/actionlint) checks GitHub's workflows for unknown keys, wrong names in `needs` and shell errors in `run`. The step does not know the schemas of GitLab CI and Kubernetes, so check those files separately when you change them. TFLint's plugin for AWS is left out: the instance types belong to the RHCS provider, and the plan gate checks them.

**Step 3, tests for subnets and workers:** nobody can change the subnets of a cluster after the create, so a wrong list should stop before it. The step runs `terraform test` with `mock_provider "aws"` and `mock_provider "rhcs"`, without a cloud.

- **Refused** are a public cluster with different numbers of public and private subnets, a private cluster with public subnets, a subnet in both lists, a wrong `machine_cidr`, an incomplete worker version, a zone of another Region, fewer subnets than zones, and a placeholder in `<angle brackets>` that nobody has filled in. Other cases check where the workers and the ingress go, that a worker version and an acknowledgement are set only when you ask for them, and the input `sign_in`.
- **Your own values** go through the same rules in a real plan, not in `make check`. The rules count the subnets and compare their IDs, but they do not know the zones. So make sure yourself that each public subnet lies in the zone of a private one.
- **The proof that these tests notice a mistake:** `scripts/prove-gate.sh` makes one on purpose. It puts all worker pools into one subnet, and this step must then fail.
- **What the provider itself refuses** shows only in a real plan (the article's Part 5), because these tests use a stand-in for it.

**Step 4, tests for the pipeline's roles:** a role that trusts too much would let another branch or project change your clusters. The tests create the roles with a stand-in for AWS and check that

- each role trusts one forge, with exactly one audience and its subject. A wildcard in the subject, a GitLab subject without `ref_protected`, no forge or two forges are refused;
- an identity provider that exists already is used and not created again, and is refused if its issuer, account or audiences do not fit;
- identity providers of clusters can be created and deleted only with the tag of a cluster in the list;
- no role can attach other policies than Red Hat's eight for the operators, and the plan role can save plans, but never read or delete them;
- the plan stops if the deploy role's inline policies are longer than the 10,240 characters that IAM allows for one role. For the same reason, one set of the three roles plan, deploy and access takes at most four clusters ([`roles-in-detail.md`](roles-in-detail.md));
- long names of operator roles are cut at 64 characters, IAM's limit for a role's name, in the same way as in `terraform/cluster/`;
- the deploy secret of Red Hat cannot be the plan secret, and Argo CD's credential is one named secret.

Here too, `scripts/prove-gate.sh` makes a mistake on purpose: it replaces `StringEquals` by `StringLike` in the trust policies, which would allow wildcards, and this step must then fail.

This step also tests `terraform/github-runner`. All filters of the webhook must match. The machine is small and has a time limit, and nothing may connect to it. Its role reads no secret and no state, and serves only this project. Wrong inputs are refused, for example a user name in place of the account's number.

**Step 5, Checkov's rules for the same roots as in step 1,** offline. They look for risky cloud settings. One rule, for example, asks that an upload which was cut off ends by itself. The state bucket ends it after one day. The example accepts these findings, each with its reason in a line `checkov:skip` in the code:

- **State bucket:** no KMS key of its own, because IAM decides who reads it. No copy in another Region: old versions protect against a mistake, and a copy would hold the clusters' administrator passwords a second time. No access log; use CloudTrail's data events if you need one. No event messages, because nothing reacts to them.
- **The cluster administrator's secret:** no KMS key of its own, and no automatic rotation. The password is part of the cluster, so a new one only in Secrets Manager would lock the pipeline out.
- **The topic of the billing alarm:** not encrypted, because a CloudWatch alarm cannot write to a topic with AWS's own key.
- **The log group of GitHub's runner:** no KMS key of its own, and kept for less than a year. It holds only the start and stop of the machines; the jobs' logs are at GitHub.

```hcl
# From terraform/cost-guard/main.tf: an accepted finding, with its reason, inside its resource
resource "aws_sns_topic" "bill" {
  #checkov:skip=CKV_AWS_26:A CloudWatch alarm cannot publish to a topic that uses the AWS managed key.
  name = "aws-bill-above-limit"
}
```

Every new finding fails the step. Checkov also checks the deploy role, although its code has a `precondition`, a condition that must hold before Terraform creates the role.

**Step 6, ShellCheck** for all scripts in `scripts/`, the tests' own scripts and the stand-ins. It finds, for example, a variable without quotation marks.

**Step 7, Gitleaks** for every file in the working tree except the downloads in `.terraform`. It keeps credentials out of Git. `scripts/no-credentials.sh` looks at the job, and the plan gate looks at the names of the inputs (Part 5). A plan file can still hold a sensitive value from a provider, so few people may read the state bucket. When you begin with Gitleaks, run `gitleaks git` once over the whole history, because a deleted secret is still in the old commits.

**Step 8, tests for the plan gate:** they show before the merge whether a change to its rules lets a dangerous plan through. The gate's real `jq` program reads the sample plans in `tests/plan-gate/`, and `tests/plan-gate/run.sh` runs this step alone.

- **These must pass:** a create, no change, version upgrades, scaling within the limit, tags, emptying a pool while its tags change, workers that follow an upgraded control plane, a new cluster after the destroy of a lost one, and removing the acknowledgement before the pools' version.
- **These must be refused:** other subnets, a cluster that would be replaced, operator roles that would be deleted or get another prefix, too many workers or too high a limit for autoscaling, an instance type that is not approved or that changes, a changed capacity reservation, an upgrade of the control plane and the workers together, a new cluster while old pools are in the state, deleting a pool that may still have workers, removing the pools' version together with the acknowledgement, and an input with a secret's name that holds a value.
- **Smaller plans** test each attribute and each protected resource type by itself, a limit that is given as text, the messages about the order of an upgrade ([`day2-and-production.md`](../operations/day2-and-production.md#a-new-openshift-version)), plans that no apply could finish, and the order of removing a pool.

If a plan says that the size or the instance type of a worker pool is known only after the apply, the gate refuses it. For an upgrade, it also refuses versions that it cannot compare. An empty value does not get this far: Terraform stops before there is a plan. A plan does not show which settings are fixed after the create, so `scripts/plan-gate.jq` has a list of them, which matches version 1.7.14 of the RHCS provider. With each upgrade of the provider, compare the list with its documentation, in the same merge request. If a setting is missing in the list, the gate can let a change pass that Red Hat does not allow.

The gate also refuses every plan when a new Terraform writes its JSON in a form that the gate does not know. Terraform numbers this form, and a new first number, such as 2.0, means that an older reader can misread it. The gate reads only 1.x. When you meet a higher number, compare the field names in `plan-gate.jq` with [Terraform's description of the JSON](https://developer.hashicorp.com/terraform/internals/json-format), then allow the new number there in the same merge request as the new Terraform. It also refuses a JSON that names no resource. A plan names every resource of the cluster, also those that stay as they are, so such a file is something else, for example Terraform's state. If the gate prints nothing at all, `scripts/plan.sh` does not keep the plan either, because a missing answer is no approval.

**Steps 9 and 10, tests for the scripts:** the tests run the scripts, the `Makefile`, the guard for GitLab and the start of the Docker image, with stand-ins for `terraform`, `aws`, `oc`, `curl` and `git`. So a fault in a script shows before it meets a real cluster. `tests/lifecycle/run.sh` runs step 9 alone, and `tests/remove-setup/run.sh` runs step 10 alone.

- **Plan refuses** a working tree with changes, ignored files such as `override.tf`, and variables such as `TF_VAR_replicas`. It never uploads a plan that the gate has refused, or one for a new cluster whose name Red Hat has already.
- **Apply refuses** a missing or wrong checksum, a commit that is no longer the newest on `main`, a plan that is older than eight hours or than the time that you set, and a new cluster whose name Red Hat has by then.
- **Also refused** are a raised limit for the workers, a wrong confirmation for destroy, and a job's token on the command line.
- **A good run** saves the plan with its commit, leaves no plan on the machine, deletes a used plan, and gives each job only its own Red Hat secret. If the deletion fails, it prints a warning, because S3 removes an unused plan after some days anyway.
- **Removing a setup** leaves a second one in the same AWS account whole, also with wrong names, in the wrong folder, and when AWS or GitLab refuses a question.

**Where the scanners come from:** `scripts/install-scanners.sh` takes TFLint and Gitleaks from container images that are pinned by digest, and checks every layer. It loads actionlint from its GitHub release and compares the checksum. It installs one exact version of Checkov from PyPI into an environment of its own, as wheels only, so no package runs code while it is built. Checkov and its dependencies are not pinned by checksum. The machine needs `curl`, `tar`, `jq`, `sha256sum` and Python 3.10 or newer with `venv`.

## What you can add for your own platform

Most of these additions find mistakes before the merge that today show only in a plan or a run. The example leaves them to you:

- run the validation also with the oldest versions of Terraform and the AWS provider that you support;
- write tests for the inputs that have a rule but no test, such as `cluster_name` and `workers_per_zone`. Today the guard checks the cluster's name, and the plan gate the largest number of workers;
- check that the machine, service and pod networks do not overlap, and that the OpenShift version fits the channel;
- check `.gitlab-ci.yml` in `make check` against the schema that GitLab publishes. It proves the form of the file, not which jobs run;
- let a tool such as Renovate propose new versions, and pin Checkov's Python packages by checksum.
