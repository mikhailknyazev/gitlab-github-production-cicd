# What this example has demonstrated

This page shows what the example has already done, on real clusters unless a point says otherwise, so that you know what you still have to try in your own account.

Unless a point names GitLab or GitHub, it applies to both. The clusters ran OpenShift 4.21 and 4.22, and on GitLab also 5.0, with self-managed GitLab Community Edition 19.6 and with GitHub Free.

## Create and change a cluster

- **A cluster from a reviewed plan.** The pipeline creates the cluster, installs Argo CD and checks the result. Apply takes only the plan whose checksum a person has entered ([GitLab](../setup/first-setup.md), [GitHub](../setup/github-form.md#the-workflows-a-person-reads-the-plan-before-apply-starts)).
- **Beside a pipeline that you have already.** On GitLab, an old pipeline can go on applying while the example's gate and its plan run beside it, until you switch the old job off and the new one takes over. This has been shown only with jobs that print text, so try the change of hands with a test cluster ([guide](../setup/your-own-pipelines.md#if-a-pipeline-already-manages-your-cluster)).
- **Changes to a running cluster.** More workers and a new tag go the same way: plan, release, check. On GitLab, the pipeline has also reduced the number of workers, and the plan gate has refused a change that would have replaced the cluster, before anybody could release it ([guide](../operations/day2-and-production.md#workers-instance-types-and-tags)).
- **The records name the person who released a change.** On GitLab, one person can merge a change, a second one release it, and a third one repeat the apply. Each attempt is a job of its own with the person's name. A person can also release their own change ([guide](../operations/plan-and-apply.md#save-who-has-released-it)).
- **The cluster's audit log in a bucket of your own.** The pipeline switches it on for a running cluster, and the first files arrive in the bucket. This has been shown on GitLab ([guide](../operations/day2-and-production.md#keep-the-audit-log-in-your-own-account)).
- **Cluster content from Git.** After a merge, Argo CD brings the change into the cluster without a pipeline, and it corrects what somebody has changed by hand. On GitLab, a team can also deliver its own content, and Argo CD refuses what it sends to another namespace ([guide](argo-cd-and-tekton.md)).
- **Argo CD reads a private repository on a GitLab of your own,** with a deploy token over HTTPS, also if the certificate comes from your own authority, or with a deploy key over SSH. Without your authority in its settings, or with another SSH key on the server, Argo CD refuses the connection and names the reason. This has been shown with Argo CD on a small Kubernetes cluster, without OpenShift ([guide](../../README-example.md#before-the-first-real-run)).

## Move a change from test to production

This way has been shown on GitLab, with one project for each environment, in two Regions of one AWS account.

- **Production moves when you decide.** Test can take a new version of the shared code first. Production's plan shows no changes until its own project takes the same commit ([guide](../setup/several-accounts.md#4-a-new-release-of-the-shared-code)).
- **One pipeline file serves the projects of two accounts.** On GitLab, each job's token named its own project, and each job got its own account's Region, state bucket and set of roles. No AWS account was part of this test ([guide](../setup/several-accounts.md#1-prepare-the-shared-project)).
- **An urgent change can overtake the others.** Production can get it alone, while the other change stays in test ([guide](../operations/test-to-production.md#an-urgent-repair)).
- **The content of the clusters moves in the same way,** first in test, then in production ([guide](../operations/test-to-production.md#the-content-of-the-cluster)).
- **Argo CD waits before it deletes what you protect.** On a small Kubernetes cluster, an object with `Prune=confirm` stayed until a person confirmed the deletion. When its file came back to Git and the person ended the waiting sync, the object stayed ([guide](../operations/test-to-production.md#protect-namespaces-and-volumes-from-prune)).

## Upgrade OpenShift

- **From 4.21 to 4.22 on GitHub, and from 4.22 to 5.0 on GitLab,** first the control plane, then the workers. An application with two replicas and a disruption budget answered throughout an upgrade that a person ran from a terminal ([guide](../operations/day2-and-production.md#a-new-openshift-version)).
- **OpenShift GitOps separately.** From a terminal, the Operator moved to a new channel on a running cluster ([guide](../operations/day2-and-production.md#a-new-channel-of-openshift-gitops)).

## Sign in without stored keys

- **A role of its own for each kind of job.** Plan, deploy and access each sign in to AWS with a token that is valid for a short time. AWS refuses the token of one job for the role of another ([GitLab](../setup/forge-settings.md), [GitHub](../setup/github-form.md#sign-in-to-aws-each-role-accepts-only-its-own-workflow-files)).
- **The guide's settings keep a person with the role Developer away from the lifecycle jobs.** On GitLab, this person cannot start or release one with a push to `main`, a pipeline on another branch, a changed pipeline file in a merge request, a schedule, or old jobs of `main`. GitLab refuses each of these, or no runner takes the job ([guide](../setup/forge-settings.md)).
- **The code of a merge request found no secret of the pipeline on the runner.** On GitLab, a job with such code looked for the runner's configuration, Docker's socket, a protected variable and the files of a lifecycle job that ran beside it, and it found none of them. Like every job, it had GitLab's own token for this one job ([guide](../setup/running-gitlab-ce.md#protect-the-runners-that-can-change-your-clusters)).
- **A cluster without an administrator's password.** Bootstrap and verify sign in to the cluster with the job's own token. With the guide's settings, the cluster refuses jobs from other branches, on GitLab also from other projects, and on GitHub from other workflows ([guide](../setup/sign-in-without-a-password.md#set-it-up)).
- **An emergency way in, shown on GitHub.** If this sign-in breaks, a temporary administrator from Red Hat still gets in, and loses the access when you revoke it ([guide](../setup/sign-in-without-a-password.md#when-the-pipeline-cannot-help)).
- **A GitLab server goes from 18.10 to 19.6 through the required stops.** On a test server, the project, its protected branch, a waiting apply and the key that signs the job tokens were still there after each stop, and the old runner took a job. When one upgrade was cut off, the backup from before it brought the server back ([guide](../setup/running-gitlab-ce.md#upgrade-through-the-required-stops)).
- **A GitLab server moves to a new name.** On a test server, both names answered, and jobs went on when the runner and the pipeline file had the new one. With an issuer address of their own, the job tokens named that address, and a check of issuer, signature and audience accepted them. AWS itself did not take part ([guide](../setup/running-gitlab-ce.md#move-gitlab-to-a-new-address)).

## Reach a private cluster

- **From GitLab,** a runner in the cluster's VPC reaches the private API. If its address is outside the cluster's machine network, the endpoint needs an additional security group ([guide](../setup/network-prerequisites.md#also-for-a-private-api)).
- **From GitHub,** a machine starts in your network for one job and disappears afterwards. From the internet, the same API gives no answer ([guide](../setup/github-form.md#reach-a-private-cluster-api-from-github)).
- **Behind a firewall that admits only listed names,** the pipeline can create, check, upgrade and remove a cluster, with its runners behind the same firewall. This has been shown on GitLab. The guide has the list of names ([guide](../setup/network-prerequisites.md#if-your-firewall-admits-only-listed-names)).

## Keep mistakes out before the merge

- **The quality gate stops faulty changes.** It finds planted mistakes in Terraform, scripts, workflows and policies, and it stops at once if its `check` job holds a credential. On GitLab, a red or unfinished gate holds the merge back ([guide](../reference/quality-gate.md)).
- **It also works on a GitLab with a certificate of your own authority.** The runner checked out the code and took the job image from GitLab's registry, before and after a change of the authority ([guide](../setup/running-gitlab-ce.md#if-the-certificate-comes-from-your-own-authority)).
- **The gate can also run on Tekton,** inside a cluster, and report its result to the merge request in GitLab, beside GitLab's own check or as the only one. As the only one, it has been shown on a small Kubernetes cluster without OpenShift. There, GitLab held a merge request back when the check was red, and also when no result arrived at all ([guide](argo-cd-and-tekton.md#try-the-quality-gate-on-tekton)).

## Recover when something breaks

The cases with a cluster have been shown on GitLab or from a terminal. GitHub uses the same scripts for them.

- **Terraform's state is lost or damaged.** The plan job stops, so that nobody creates a second cluster by mistake. With an earlier version from the bucket, the next plan is empty again ([guide](../operations/day2-and-production.md#if-the-state-is-damaged-or-gone)).
- **A cluster has to go, and its state is gone for good.** The commands for this case removed only the lost cluster's roles and OIDC provider. A neighbor whose name begins with the same letters kept everything, also with a wrong address or a wrong account. This was tried against a stand-in for AWS, not on a real cluster ([guide](../operations/removing-a-cluster.md#if-terraforms-state-is-lost)).
- **The whole cluster is lost.** The pipeline builds it again under the same name, and Argo CD brings its content back from Git ([guide](../operations/day2-and-production.md#if-the-cluster-itself-is-gone)).
- **An application needs its data back.** The data comes back from a snapshot of the application's disk. A PostgreSQL database refused its files under the new namespace's user number. With the old number it started, and the row that was committed before the snapshot was there ([guide](../operations/day2-and-production.md#data-from-a-snapshot)).
- **Argo CD cannot reach Git.** The applications go on running, an alert tells you, and Argo CD catches up by itself when Git is back ([guide](../operations/day2-and-production.md#who-notices-that-something-is-wrong)).
- **A create job is killed halfway.** A person finds the cluster by its name at Red Hat, removes it, and lets destroy clean up the rest ([guide](../operations/removing-a-cluster.md#a-create-that-was-cut-off)).
- **A GitLab server of your own is lost.** On an empty server in a closed network, the backup and its secrets file brought back a project, its protected branch, an old pipeline and the keys that sign the job tokens. With the backup alone, GitLab could not read these keys ([guide](../setup/running-gitlab-ce.md#test-the-restore-in-a-network-without-a-way-out)).
- **Somebody hears of it when Argo CD stands still.** With the versions and the settings of OpenShift 4.22 on a test machine, both alerts reached a web service, and so did the message that the fault was over. A real on-call service did not take part ([guide](../operations/day2-and-production.md#who-notices-that-something-is-wrong)).

## Remove a cluster and stop its costs

- **Destroy checks before it deletes.** It stops if the confirmation is wrong or if delete protection is on ([guide](../operations/removing-a-cluster.md#what-destroy-does-in-order)).
- **A check for what is left in AWS.** After the removal, it named a security group on both forges, and on GitLab also a disk and a snapshot that were kept on purpose. It finds only what carries one of the cluster's two tags ([guide](../operations/removing-a-cluster.md#what-can-be-left-behind)).
- **It works without the forge, too.** A person can remove a cluster from a terminal when GitLab or GitHub is down ([guide](../operations/removing-a-cluster.md#from-a-terminal)).
- **One of two setups in the same AWS account goes, the other one stays.** `scripts/remove-setup.sh` can remove the one that made the identity provider, or the one that only uses it. In both cases, the plan of the other setup shows no changes. This has been shown against a stand-in for AWS, not in a real account ([guide](../setup/first-setup.md#if-another-environment-stays)).

## How long the steps take

Plan with these times for a small cluster with two or three workers:

| Step | Time |
| --- | --- |
| Create | 15 to 30 minutes |
| Bootstrap and verify | about 5 minutes, and the start of the runner |
| Upgrade | about 40 minutes for the control plane, and 25 for a small worker pool, each counted from its apply |
| Remove | 15 to 30 minutes, and longer if something is left behind |
| Rebuild a lost cluster | an hour and a half, from the pipeline or from a terminal, and longer if something needs a repair ([each step](../operations/day2-and-production.md#how-long-a-rebuild-takes-and-what-comes-back)) |

## Try these first in your own environment

Some things depend on your people, your accounts or your network. Try the ones that you need on a test cluster, so that none of them fails for the first time in production:

- **A second person who releases.** Let a colleague release one real plan, if your rules ask for two people ([guide](../operations/test-to-production.md#bring-one-change-to-production)).
- **The mail of the billing alarm.** Trigger it once, because a lost mail looks the same as a low bill ([guide](../operations/removing-a-cluster.md#a-billing-alarm-for-forgotten-clusters)).
- **Production in an AWS account of its own.** Begin with a small change, such as a tag, and look for values of the test account in production's first plan ([guide](../setup/several-accounts.md)).
- **The removal of one of two environments in the same AWS account.** Afterwards, start a plan of the one that stays ([guide](../setup/first-setup.md#if-another-environment-stays)).
- **An upgrade that Red Hat wants you to acknowledge.** Practice it before production needs it. An upgrade that has begun cannot be cancelled ([guide](../operations/day2-and-production.md#a-new-openshift-version)).
- **Your own firewall.** Your Git server, your registry and your applications have names of their own, and a vendor can change its names. Watch the firewall's log during the first run ([guide](../setup/network-prerequisites.md#if-your-firewall-admits-only-listed-names)).
- **A certificate of your own authority, at AWS and at the cluster.** Try the sign-in to AWS with a plan, and the sign-in to a cluster with a test cluster ([guide](../setup/running-gitlab-ce.md#if-the-certificate-comes-from-your-own-authority)).
- **A GitHub App for Argo CD.** Let Argo CD read one private repository with it ([guide](../../README-example.md#before-the-first-real-run)).
- **A removal timer.** The example has none. A timer on a separate machine can remove a cluster without the forge. If you write one, watch it do this once with a test cluster ([guide](../operations/removing-a-cluster.md#a-timer-for-clusters-with-an-end-date)).
- **The restore of your own database.** A database checks its files when it starts, so practice with yours ([guide](../operations/day2-and-production.md#data-from-a-snapshot)).
- **The audit log.** Look whether its files arrive in your bucket, because the cluster runs just as well without them ([guide](../operations/day2-and-production.md#keep-the-audit-log-in-your-own-account)).
- **Several repositories that share one workflow on GitHub.** Begin with two test repositories, because a fault in the shared files reaches all of them.
- **Forks and other people on GitHub.** Before you let others contribute, check that a person outside your list cannot start a run ([guide](../setup/github-form.md#four-checks-between-a-run-and-your-cluster)).
- **Tekton as the only gate.** Try it in a test project with [three merge requests](argo-cd-and-tekton.md#try-the-quality-gate-on-tekton), of which GitLab must block two.
- **GitLab.com, paid subscriptions and other forges.** Read the vendors' pages before you decide, because subscriptions and prices change ([guide](other-forges.md)).
