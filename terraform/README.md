# The Terraform code of this example

Terraform creates the cluster here, and also what the pipeline needs around it: a place for the state, AWS roles, a billing
alarm, and machines for private clusters on GitHub. Each of the five folders is a *root*: Terraform applies it by itself, and it has
a state of its own.

## The five roots, in the order in which you need them

| Root | What it creates | Who applies it, and when |
|---|---|---|
| `state-bucket/` | The S3 bucket for the state of every cluster and for the saved plans | An administrator, once, before everything else |
| `pipeline-trust/` | The three AWS roles of the pipeline, for plan, deploy and access, and the trust in GitLab or GitHub | An administrator, once, when the bucket and the secrets are there. Again for each new cluster, whose name goes into its list |
| `cost-guard/` | The alarm on the AWS bill, which also tells you when a cluster was forgotten | An administrator, once, before the first cluster |
| `github-runner/` | The starter that gives a job on GitHub a machine inside the network of a private cluster | An administrator, only if you use GitHub and a cluster has a private API |
| `cluster/` | One ROSA HCP cluster with its worker pools, operator roles and sign-in | The pipeline. A person reads the plan before an apply, and types a confirmation before a destroy |

The pipeline never applies the first four, because a pipeline that can change its own roles can give itself any right
([what each role may do](../docs/reference/roles-in-detail.md#what-each-role-may-do)).

- **To set up the first four,** follow [Before the first real run](../README-example.md#before-the-first-real-run). It also says what you prepare
  outside Terraform, such as the network and the Red Hat service accounts. The starter has
  [a section of its own](../docs/setup/github-form.md#set-up-test-and-remove-the-codebuild-starter).
- **To create or change a cluster,** edit its folder under `clusters/`, not the code here. All clusters share `cluster/`, so a change to
  this code reaches each of them with its next plan.
- **To keep:** `state-bucket/` and `cost-guard/` have their state only in their own folder, and Git ignores it. Do not lose
  these files. The other three roots keep their state in the bucket.

## The files

| File | What it holds |
|---|---|
| `state-bucket/main.tf` | The whole root: the bucket with its old versions, the block on public access, and the rules that delete unused plans and old copies |
| `pipeline-trust/trust.tf` | Who may take each role: the forge's identity provider, and the exact project, branch and workflow |
| `pipeline-trust/roles.tf` | What each of the three roles may do |
| `pipeline-trust/variables.tf` | The inputs, such as the clusters' names, the bucket and the secrets. You give them in a file `trust.tfvars` |
| `pipeline-trust/outputs.tf` | The names (ARNs) of the roles, which go into the repository's variables on GitHub, and the audiences. On both forges, the deploy role's ARN is also the input `creator_arn` of each cluster |
| `cost-guard/main.tf` | The whole root: the alarm and the topic that sends its messages |
| `github-runner/main.tf` | The whole root: the CodeBuild project, the filter for jobs, its role, its log and its network rules |
| `cluster/cluster.tf` | The cluster itself, and how long Terraform waits for it |
| `cluster/pools.tf` | The worker pools: their number, instance type and version |
| `cluster/identity.tf` | The cluster's own identity: its OIDC configuration, the identity provider in AWS, and the eight operator roles |
| `cluster/access.tf` | The way in: the administrator's password in a secret, or the sign-in with short-lived identities |
| `cluster/variables.tf` | The inputs of a cluster, with the rules that they must meet. The values stand in `clusters/<name>/cluster.tfvars` |
| `cluster/outputs.tf` | What later jobs read, such as the API's address and the cluster's ID |
| `versions.tf` in `cluster/` and `pipeline-trust/` | The versions of Terraform and its providers, and the place of the state. The other roots have this at the top of `main.tf` |
| `.terraform.lock.hcl` in each root | The exact provider versions with their checksums. The pipeline accepts no others, so keep this file in Git |
| `tests/` in `cluster/`, `pipeline-trust/` and `github-runner/` | Terraform's own tests, which need no cloud ([how to run one](../tests/README.md#the-tests-that-stand-elsewhere)) |
