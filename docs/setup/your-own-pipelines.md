# From this example to your own pipelines

This page shows how you bring the example into your own environment, one step at a time. If a pipeline already manages your cluster, start with the next section. Try the steps on a separate test cluster before you change how the existing one is managed.

## If a pipeline already manages your cluster

Keep your Terraform code and its state. Write down the account, the Region, the cluster, and the bucket and key of the state, and keep a protected copy of the state. For the first comparison, use the same versions of Terraform and its providers as before. Take the example's cluster folders, scripts, runner tags and roles as a model for your own pipeline, and let its jobs create and destroy only a test cluster with a state of its own.

1. **Add the quality gate first,** the pipeline for checks. Let it check your own Terraform code, and require it for each merge request. Give its runner no credentials for AWS or Red Hat. While the old pipeline still needs its AWS key, only its protected deployment job may read that key. If this key, or another credential for deployments, is in a variable that the quality gate could read too, move it before you turn the gate on.
2. **Then prepare the sign-in and the plan.** Set up the trust in AWS, the protected runner and the rights of the plan role while the old pipeline goes on working. The plan role may lock the state and save the plan where only the apply job and your reviewers can read it. It needs no right to change the cluster. Until the next step, the new pipeline must only plan. On GitHub, disable the example's workflows `apply` and `destroy` in the repository's tab Actions. On GitLab, [one file holds both pipelines](#two-pipelines-in-one-file-on-gitlab). Try the new sign-in, and make a plan with your existing state. Leave your backend and the state's key as they are, because with an empty state of the example, Terraform would plan a second cluster. With the same code, state, account, Region and tool versions as in the old pipeline, this plan should show no changes. If it shows some, for example because somebody has changed the cluster by hand, clear them up before you go on.
3. **Let only one pipeline change the cluster at any time.** Turn off the old apply, cancel its waiting and scheduled jobs, and wait until a running one has ended. Then set its AWS key to inactive, because a person can still repeat an old job of an earlier pipeline, and it would run as it was. So the two never write the same state. In return, changes to the infrastructure have to wait until the new one works. Turn on the new apply only when it checks the account, the state and the commit, locks the state, and applies only the saved plan that a person has read and released with the checksum from the plan's log. Take over the [plan gate](../reference/quality-gate.md#what-each-step-checks), too. Terraform shows a new `machine_cidr` or another worker type as an ordinary change with `0 to destroy`, although both are fixed when the cluster is created. Keep the old job switched off. Delete its key when the new pipeline has applied a change and you have tried how to recover from a failed run. If you must go back before that, stop the new pipeline and read the state before you activate the key and turn on the old one. After the key is deleted, the way back is the recovery that you have tried, with a fresh sign-in.
4. **Try the removal on a test cluster.** Create one with the new pipeline and remove it. Check that its state is empty, and that AWS and Red Hat no longer show it. Keep the state of your existing cluster, and the old steps to recover it, until the new ones have worked. When you remove that cluster one day, read the destroy plan for exactly its state first.

### Two pipelines in one file on GitLab

GitHub keeps each workflow in a file of its own. GitLab reads one `.gitlab-ci.yml`, so bring the example's parts into yours:

- **The header, the include and the job `check`.** The header is the part with `spec:` above the line `---`, and it stands at the top of the file. It holds the input `cluster`, which the include needs. Copy the scripts, the tests and the settings of the checkers too, because the job `check` runs them.
- **One `workflow` and one list of `stages`.** Keep your own stages and add those of the example. If the stage of an old job is missing in the list, GitLab starts no job at all.
- **A new name for each old job that is called like a job of the example,** for example `apply` or `check`. GitLab makes one job of two with the same name. Change the new name also where another job names it under `needs`.
- **A rule for each old job.** A job without rules also starts in the pipeline that you start by hand for the new plan. With this rule, the old apply starts only when `main` changes, as before: `if: $CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH`.
- **Only the plan of the example.** Until the old apply is switched off, add these lines below `include`. Name all four jobs, because `bootstrap` needs `apply`:

```yaml
# Purpose: the example's pipeline only plans. Take these lines out when the old apply is switched off and has no key any more.
# Common failure: a job is missing here. GitLab then refuses to start the pipeline, or offers that job to a person.
apply:
  rules: [{ when: never }]
bootstrap:
  rules: [{ when: never }]
verify:
  rules: [{ when: never }]
destroy:
  rules: [{ when: never }]
```

Look at the list of jobs in a merge request, after a merge and in a pipeline that you start by hand, before you trust any of them.

## Steps to the first cluster

Step 1 needs no cloud account and costs nothing. In steps 2 to 5, you pay a little for storage in AWS, the billing alarm and the runners, and for the server if you run GitLab yourself. The cluster costs money from step 6 on.

1. **Check every change before the merge.** Start with the quality gate, the pipeline for checks, because it needs no cloud access ([`quality-gate.md`](../reference/quality-gate.md)). `make check` runs the same checks on your own machine, once you have [installed the tools](../../README.md#run-the-offline-checks).
   - It works when a good change passes, and one with a mistake that you have made on purpose does not. `scripts/prove-gate.sh` makes such mistakes for you, one at a time.
2. **Let each job sign in without a stored cloud key.** Prepare AWS, Red Hat and the forge in the order of [`first-setup.md`](first-setup.md) for GitLab, or of [`github-form.md`](github-form.md#setting-it-up-in-order) for GitHub. If you run your own GitLab server, test a full restore before a cluster depends on it ([`running-gitlab-ce.md`](running-gitlab-ce.md)).
   - It works when the plan job signs in, and when a lifecycle run from another branch is refused. On GitLab, also type a variable of your own into the form: GitLab must refuse it before a job starts ([the setting](forge-settings.md#the-project)).
3. **Decide who may release a change.** A plan changes no cluster and needs no approval, while apply waits for a person. On GitLab, only the people on the [merge list of `main`](forge-settings.md#the-project) can release one. On GitHub, your [list of deployers](github-form.md#four-checks-between-a-run-and-your-cluster) names them. Keep this list short.
   - It works when somebody who is not on the list cannot release a change. On GitHub, either the repository's execution policy refuses the run, or the run starts and its guard step stops it.
4. **Run only the plan that was reviewed.** `clusters/demo-public/` is a good first cluster, because it needs no runner inside a private network and can be removed without an extra change. Put your own values into its files, and add its name to the pipeline and to the AWS roles ([the steps](../design/use-cases.md#a-platform-team-gives-clusters-to-many-product-teams)). Then run its plan job until [the plan](../operations/plan-and-apply.md#read-the-plan) has no surprises.
   - It works when apply refuses a checksum with one wrong character. You can try this safely, because apply then stops before it changes anything.
5. **Set limits before you spend money.** Choose the largest cluster and the machine types that the plan gate accepts, switch on the billing alarm, and give each test cluster [an end date](../operations/removing-a-cluster.md#a-timer-for-clusters-with-an-end-date).
   - It works when the plan gate refuses a plan with one worker more than your limit, and when the alarm's mail address is confirmed.
6. **Create the cluster, and remove it again.** So you have seen the whole way before anything depends on it. Before the create, go through [what is left before the first apply](first-setup.md#what-is-left-before-the-first-apply) on GitLab, or steps 5 to 8 of [the setup on GitHub](github-form.md#setting-it-up-in-order). For the removal, follow [`removing-a-cluster.md`](../operations/removing-a-cluster.md) from its beginning.
   - It works when verify is green after the create, and when Terraform, AWS and Red Hat all show after the destroy that the cluster is gone ([where to look](../operations/removing-a-cluster.md#who-can-say-that-a-cluster-is-gone)). If the destroy job ends red, go on with [this section](../operations/removing-a-cluster.md#when-the-destroy-job-ends-red).
7. **Write down who enforces each rule.** For each safeguard, note whether the forge, AWS, a script or an agreement in your team enforces it, and how you have tried it. Begin with two questions: who can release apply, and who makes sure that a second person has read the plan? This list shows where a paid subscription or one more check would help you ([`other-forges.md`](../design/other-forges.md)).
8. **Then grow by one change at a time:** more [content for Argo CD](../design/argo-cd-and-tekton.md#argo-cd-the-cluster-follows-git), [a second cluster](../design/use-cases.md#a-platform-team-gives-clusters-to-many-product-teams), and a cluster with [a private API](network-prerequisites.md#also-for-a-private-api).

## Decisions before the first production cluster

Make these decisions before you create the first production cluster. Some are final at the create, and the others are much work to change later. [`decisions.md`](../design/decisions.md) compares the alternatives.

| Decide | Why early | Where it is described |
|---|---|---|
| The network: subnets and address ranges | final at the create | [`network-prerequisites.md`](network-prerequisites.md) |
| A private or a public API | final at the create | [`network-prerequisites.md`](network-prerequisites.md) |
| The cluster's encryption: keys of your own for its disks and for etcd, and FIPS | final at the create; the example has no input for them, so add one to `terraform/cluster/` | Part 7 of the article |
| How bootstrap and verify sign in: with a password or with ID tokens | final at the create | [`sign-in-without-a-password.md`](sign-in-without-a-password.md) |
| An AWS account, forge project and Red Hat service account for production | a cluster cannot move to another AWS account, and the pipeline's rights are tied to all three | [`several-accounts.md`](several-accounts.md) |
| Which environments you need, and who releases a change in each | every later change takes this way | [`test-to-production.md`](../operations/test-to-production.md) |
| How people sign in to a cluster, and what they may do there | the sign-in and an access for emergencies must be tested before anybody depends on the cluster | [Giving a cluster to a product team](../operations/day2-and-production.md#giving-a-cluster-to-a-product-team) |
| The backup of application data | the pipeline brings back the cluster, but not this data | [Backup and rebuild](../operations/day2-and-production.md#backup-and-rebuild) |
| How applications get their secrets | a secret that was once in Git stays in its history | [Argo CD: the cluster follows Git](../design/argo-cd-and-tekton.md#argo-cd-the-cluster-follows-git) |
| Who hears of a fault between two runs | the pipeline reports nothing when nobody starts it | [Who notices that something is wrong](../operations/day2-and-production.md#who-notices-that-something-is-wrong) |

## Practice on a test cluster

Rehearse these procedures on a test cluster before you need them in production:

- **A release by a second person,** who has not written the change ([the steps](../operations/test-to-production.md#bring-one-change-to-production)). Without a paid subscription, this is an agreement in your team, so decide who does it.
- **An upgrade to a new OpenShift version,** with your real applications ([the steps](../operations/day2-and-production.md#a-new-openshift-version)).
- **The rebuild of a lost cluster,** with the data of one application ([the steps](../operations/day2-and-production.md#if-the-cluster-itself-is-gone)).
- **A destroy from a terminal,** for a day on which the forge is down ([the steps](../operations/removing-a-cluster.md#from-a-terminal)).

[`demonstrated.md`](../design/demonstrated.md#try-these-first-in-your-own-environment) names more points to try in your own environment, and how long each step takes.
