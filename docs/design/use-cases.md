# From a need to the files that answer it

Find the situation that is closest to yours. Each one says how the example answers it, links to the files, and names what your team still has to decide.

The *quality gate* checks every proposed change. The *lifecycle pipeline* has five jobs: plan, apply, bootstrap (installs Argo CD, which brings the content from Git into the cluster), verify (checks the cluster) and destroy. The *plan gate* is a program that checks each plan before a person reads it.

## A platform team gives clusters to many product teams

Your team writes the code once, however many clusters it hands over.

- **Answer:** one Terraform configuration for all, one small folder for each cluster, and Argo CD for what runs inside. A repair reaches each cluster with its next plan and apply.
- **Left for you:** decide how the product teams sign in and what they may do ([`day2-and-production.md`](../operations/day2-and-production.md#giving-a-cluster-to-a-product-team)). For more than four clusters or more than one AWS account, follow [`several-accounts.md`](../setup/several-accounts.md).
- **Read:** Parts 1, 4 and 6. **Files:** `terraform/cluster/`, `clusters/`, `terraform/pipeline-trust/`.

To add a cluster:

1. Create `clusters/<name>/` with `cluster.tfvars`, `root-application.yaml` and `gitops/`. The new name goes into `cluster_name` and into `path` in `root-application.yaml`. If `path` names another cluster's folder, Argo CD installs that cluster's content here. The plan prints a line about it, but does not stop.
2. Add the name to the pipeline's list: `.gitlab-ci.yml`, or `plan.yml`, `apply.yml` and `destroy.yml` on GitHub.
3. Add it to `cluster_names` in `terraform/pipeline-trust/`, the configuration of the pipeline's AWS roles.
4. Let an administrator apply this configuration from a terminal, because the pipeline may not change its own roles.

## Clusters exist already and must be managed in the same way

Is your cluster already managed with Terraform? Then keep its code and state, and follow [the steps for that case](../setup/your-own-pipelines.md#if-a-pipeline-already-manages-your-cluster). This section is for clusters that were created in another way, for example with the `rosa` CLI. They can follow the same rules only if you replace them.

- **Answer:** this pipeline cannot take over such a cluster, because `terraform import` does not bring back every setting of a ROSA HCP cluster. So replace it: create a new one beside it with the pipeline, let Argo CD install the same content, restore the data of the applications, move the traffic, and remove the old cluster with the tool that created it.
- **Left for you:** the manifests of the old cluster in Git, a backup of its data, and the move of the traffic. You pay for both clusters during this time.
- **Read:** Parts 1 and 6. **Files:** `clusters/<name>/`, [`day2-and-production.md`](../operations/day2-and-production.md).

## Short-lived clusters for tests, demos and training

A test cluster should cost money only while you use it.

- **Answer:** the pipeline removes what it has created, looks for leftovers, and limits the size before the apply. A billing alarm, which an administrator creates once, watches the bill.
- **Left for you:** before each destroy, let the applications give back their disks and load balancers, which can stay in AWS and cost money. On OpenShift 4.22, one security group can stay. The destroy job then ends red, and you [delete the group by hand](../operations/removing-a-cluster.md#what-can-be-left-behind). If clusters must go at a fixed time, build a timer ([`removing-a-cluster.md`](../operations/removing-a-cluster.md)). To see on AWS's bill what the clusters of each team cost, make the tag `cost-center` a cost allocation tag in the AWS account that pays the bill.
- **Read:** Part 2. **Files:** `scripts/destroy.sh`, `scripts/left-behind.sh`, `scripts/plan.sh`, `terraform/cost-guard/`.

## An audit asks who released which change

You can answer from records, without asking the people involved.

- **Answer:** every change comes through a merge request (in a private repository on GitHub Free, only by your team's rule). A person whose name is recorded starts the apply with the plan's checksum. AWS CloudTrail records each sign-in to a role with the project and the job, or with the workflow run on GitHub.
- **Left for you:** keep the logs of plan and apply in a safe place, because a saved plan is deleted after use ([the commands](../operations/plan-and-apply.md#save-who-has-released-it)). If the forge itself must insist on a second approver in a private repository, choose a paid subscription. If you need more than 90 days of CloudTrail, create a trail.
- **Read:** Parts 2, 4 and 8. **Files:** `ci/lifecycle.gitlab-ci.yml`, `.github/workflows/apply.yml`, `terraform/pipeline-trust/trust.tf`, `scripts/apply.sh`.

## Security wants a short list of who can open the cluster

If you choose the setting `sign_in` before you create the cluster, you can name each person and each job that can open it. There is no password then that somebody could pass on.

- **Answer:** with the setting `sign_in` in `cluster.tfvars`, the cluster has no administrator's password. Bootstrap and verify sign in with ID tokens that are valid for a short time. [`sign-in-without-a-password.md`](../setup/sign-in-without-a-password.md) lists every other way in.
- **Left for you:** the choice of `sign_in` before the cluster is created, the sign-in of your people, and two names for emergencies.
- **Read:** Parts 4 and 6. **Files:** [`sign-in-without-a-password.md`](../setup/sign-in-without-a-password.md), `terraform/cluster/access.tf`, `scripts/first-admin.sh`.

## A closed network: no cluster API on the internet

The pipeline works without opening the cluster's API to the internet.

- **Answer:** plan, apply and destroy never call the cluster's API, so they stay outside its network. Only bootstrap and verify run inside, and they cannot create or delete a cluster.
- **Left for you:** the network, the cluster-access runner in that network, and, if its address needs one, the additional security group on the endpoint ([`network-prerequisites.md`](../setup/network-prerequisites.md)).
- **Read:** Part 6. **Files:** `clusters/demo/`, `scripts/bootstrap.sh`, `scripts/verify.sh`.

## A cluster is lost and must be built again

Nobody has to remember how the lost cluster was set up, because Git describes it. The data of the applications comes back from their own backup.

- **Answer:** the cluster's inputs and its manifests are in Git. The pipeline builds the cluster again, and Argo CD brings its configuration back. Allow an hour and a half until the new cluster is checked, and more for the data of your applications. Keep everything that you need in Git, because only that comes back by itself.
- **Left for you:** backups of the applications' data, a change to the AWS roles that your applications use, because they must trust the OIDC issuer of the new cluster, and a test of the whole rebuild from your pipeline on a test cluster ([`day2-and-production.md`](../operations/day2-and-production.md#backup-and-rebuild)).
- **Read:** Parts 5 and 6. **Files:** `clusters/<name>/`, `terraform/cluster/`, `terraform/state-bucket/`.

## A move to another Git platform

The scripts, the Terraform code and the safety checks move with you.

- **Answer:** the work is done by the `Makefile` and `scripts/`, which are the same on GitLab and GitHub. For another forge (the platform for code and CI/CD), change the check for the newest commit in `scripts/lib.sh` and, in `terraform/pipeline-trust/`, the issuer that AWS trusts. You write its pipeline file and its sign-in step, and set up its project.
- **Left for you:** the move itself, with a test cluster first. [`other-forges.md`](other-forges.md) has the order of the steps.
- **Read:** Parts 1 and 8. **Files:** `Makefile`, `scripts/`, `.gitlab-ci.yml`, `.github/workflows/`.

## Many people propose changes, and none of them may reach a cloud key

Everybody can propose a change, also people who must not reach AWS.

- **Answer:** the quality gate holds no credential, its runner has none, and AWS refuses every branch except `main`. `scripts/no-credentials.sh` finds a credential that got there by mistake. It cannot stop a merge request that changes the script itself.
- **Left for you:** on GitHub Free, `main` is not protected in a private repository, so add the measures in [`github-form.md`](../setup/github-form.md).
- **Read:** Parts 3 and 4. **Files:** `scripts/no-credentials.sh`, `scripts/gitlab-guard.sh`, `terraform/pipeline-trust/trust.tf`, [`forge-settings.md`](../setup/forge-settings.md).

## A typing mistake must not order thirty workers

An extra digit stops at the plan and never reaches your bill.

- **Answer:** before a person reads the plan, the plan gate refuses a cluster with more workers than you allow, and every instance type that is not in your list. As it comes, the limit is six workers, twice the size of the example cluster.
- **Left for you:** your own limits in `scripts/plan.sh`, and the tests that go with them.
- **Read:** Parts 2 and 5. **Files:** `scripts/plan.sh`, `scripts/plan-gate.jq`, `tests/plan-gate/`, `tests/lifecycle/`.

## A change must work in test before it reaches production

Your users never meet a new version or setting that nobody has tried.

- **Answer:** test and production use the same pipeline and the same code. A change runs on a test cluster first. Then the same change is merged for production, which gets a plan and a release of its own.
- **Left for you:** choose your environments, and agree who releases a change for production. Give production an AWS account and a project of its own ([`several-accounts.md`](../setup/several-accounts.md)).
- **Read:** Parts 1 and 2. **Files:** [`test-to-production.md`](../operations/test-to-production.md), `clusters/`, `scripts/plan.sh`.

## A production cluster must not disappear by accident

One wrong merge or click is not enough to delete a cluster.

- **Answer:** the plan gate refuses a plan that deletes or replaces a cluster, or that removes a worker pool which an earlier change has not emptied. Destroy needs its own job, a typed confirmation, and an earlier reviewed change that switches off delete protection.
- **Left for you:** before you empty a pool, make sure that its applications have room elsewhere. The plan gate counts workers and does not see pods.
- **Read:** Parts 2 and 5. **Files:** `scripts/plan-gate.jq`, `scripts/destroy.sh`, `terraform/cluster/variables.tf`.

## Two people work on the same cluster at the same time

Colleagues need not agree in a chat who may apply next.

- **Answer:** the pipeline makes one change at a time for each cluster. If somebody changes the cluster from a terminal between plan and apply, apply refuses the plan ([how](architecture.md#what-protects-a-cluster)).
- **Read:** Parts 2 and 5. **Files:** `scripts/lib.sh`, `scripts/apply.sh`, `ci/lifecycle.gitlab-ci.yml`.

## The cluster must grow, or get a new OpenShift version

Both are a few changed lines, and a wrong order is refused.

- **Answer:** more workers are one change in `cluster.tfvars`. A new minor version of OpenShift takes three, one after the other ([the steps](../operations/day2-and-production.md#a-new-openshift-version)), and the plan gate refuses workers that go before the control plane or together with it.
- **Left for you:** a test of the upgrade on another cluster first ([`day2-and-production.md`](../operations/day2-and-production.md#a-new-openshift-version)).
- **Read:** Part 2. **Files:** `clusters/<name>/cluster.tfvars`, `terraform/cluster/pools.tf`, `scripts/plan-gate.jq`.

## The forge is down and a cluster must go

An outage of the forge need not keep a cluster on your bill.

- **Answer:** an administrator runs `make "cluster.<name>.destroy"` from a terminal, with their own sign-ins to AWS and Red Hat.
- **Left for you:** two people who have practiced it on a test cluster. Allow about 30 minutes.
- **Read:** Parts 1 and 7. **Files:** [`removing-a-cluster.md`](../operations/removing-a-cluster.md), `scripts/run.sh`, `scripts/destroy.sh`.
