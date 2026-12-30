# Other forge options: GitLab.com, paid subscriptions and other forges

This page helps you to choose another forge or subscription than GitLab Community Edition. GitLab.com fits if you do not want to run a server. A paid subscription fits if the forge itself must enforce approvals by named people. Compare what each one offers today before you decide: [GitLab subscriptions](https://docs.gitlab.com/subscriptions/choosing_subscription/), [GitLab Dedicated](https://docs.gitlab.com/subscriptions/gitlab_dedicated/), [GitLab CE-to-EE conversion](https://docs.gitlab.com/update/convert_to_ee/package/) and [GitHub plans](https://docs.github.com/en/get-started/learning-about-github/githubs-plans). The limits below are those of December 2026 and can change.

## GitLab.com Free

On GitLab.com, you have no server to run, back up and upgrade. By GitLab's documentation, it has everything that the pipeline of Parts 2 to 7 needs. If your audit asks for the logs of the server itself, run GitLab yourself. These points differ from a server of your own:

- The free edition has five users in a private top-level group; a larger team needs a paid subscription. Its 400 compute minutes per month count only for GitLab's hosted runners, not for your own.
- For new projects in new namespaces, pipeline variables are set to *No one allowed* (the article's Part 7).
- GitLab.com's hosted runners are shared, accept jobs from any branch, and stand outside your network. Use them only for the quality gate, and register `lifecycle` and `cluster-access` runners of your own (Parts 6 and 7).
- **Name the project's number as well,** because a path on GitLab.com can come into other hands. For GitLab.com, AWS can compare this number in the token, and [AWS and GitLab recommend it](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_policies_iam-condition-keys.html). In `trust.tfvars`, write `host = "gitlab.com"` and add `project_id`. Without it, the plan of the roles is refused. The number stands on the project's front page, in the menu with the three dots. A server of your own has no such check in AWS, so leave `project_id` out there.

## Paid GitLab subscriptions

With a paid subscription, GitLab itself enforces rules that are only an agreement in your team on the free one.

- **The tiers** are Free, Premium and Ultimate, on GitLab.com and on a server of your own. A server has one tier. GitLab Dedicated is a server of its own that GitLab runs for you in one of the AWS Regions that it supports, with Ultimate only.
- **The way there:** Enterprise Edition without a subscription has the features of Free, and one activation code turns on a paid tier. Community Edition (MIT core) must first be converted.
- **Premium** is enough if GitLab itself must ask a named person before an apply. It adds protected environments with named approvers and a list of who may deploy, reviews that Code Owners must give, audit events for groups and projects, and on your own server a standby (Geo).
- **Ultimate** adds security scans that you enforce from one place.

## Paid GitHub subscriptions

Choose Pro or Team to protect `main` in a private repository. Choose Enterprise if the apply job must wait for a named reviewer.

- **Pro and Team** add protected branches, rulesets, required reviews, and environments with secrets and branch filters. In a private repository, a job that waits for an approval needs Enterprise.
- **Enterprise** adds named reviewers before a job runs, and sends the audit log to another system.
- **A public repository on Free** has required reviewers, too. But everybody can read its logs, and with them the AWS account IDs, role names and CIDRs.
- **Runners:** with every subscription, you bring the runners inside your AWS network yourself, and pay AWS for them.

## Let GitLab or GitHub ask for a named approver

For a private repository, GitLab Premium or GitHub Enterprise can hold apply and destroy until a named person approves. On GitLab, somebody must then still start the job. These steps follow from the documentation, so try them on a test cluster first.

- **GitLab Premium:** [protect the environment `cluster-lifecycle`](https://docs.gitlab.com/ci/environments/protected_environments/), add [approval rules](https://docs.gitlab.com/ci/environments/deployment_approvals/), and take `action: prepare` out of apply and destroy in `ci/lifecycle.gitlab-ci.yml`. With `action: prepare`, GitLab [creates no deployment](https://docs.gitlab.com/ci/environments/#access-an-environment-for-preparation-or-verification-purposes), and so it asks no approver. Without it, *Prevent outdated deployment jobs* can also stop an older apply for another cluster. The AWS roles stay as they are.
- **GitHub Enterprise:** create an environment with required reviewers, and name it in the apply and destroy jobs of `apply.yml` and `destroy.yml`. The AWS roles stay as they are, because the token's subject holds the branch and the workflow, not the environment.

**Who counts as the second person:** both forges compare the approver with the person who started the run, not with the author of the change. GitLab does not let the person who started the run approve it, [by default](https://docs.gitlab.com/ci/environments/deployment_approvals/). GitHub does so only if you select *Prevent self-review*. There, also clear *Allow administrators to bypass configured protection rules* ([GitHub's settings](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments)). So the author can still approve a run that a colleague has started. Therefore, also require that another person approves the merge request. Otherwise, a change can reach production although nobody but its author has read it.

## Another forge

Four questions show whether another forge fits this design:

1. Can it give a job an OIDC ID token, from an issuer that AWS can reach, with the branch and its protection in the subject?
2. Can a job wait until a person with the right to do so releases it?
3. Can a runner in your VPC be reserved for bootstrap and verify against a private API?
4. Can a failed quality gate stop a merge?

Without the ID token, you would have to store an AWS key in the forge, so look for another one then. Where another answer is no, AWS IAM, the scripts or a rule of your team must do the work, as on GitHub Free.

If the forge fits, keep the state bucket, the Terraform code and the scripts. Enter the address and the subject of its ID tokens in `terraform/pipeline-trust/`, change in `scripts/lib.sh` how the scripts ask for the newest commit, and write its pipeline file, in which each job gets its ID token.

## Moving a cluster from one forge to another

You can change the forge and keep the cluster, because its state stays in your state bucket.

**Never apply a plan on one forge that was saved on another,** because the two do not know each other's queue. Each set of roles (plan, deploy and access) therefore trusts one forge. For other clusters on a second forge, create a second set with another name, and move nothing.

The steps below follow from the design. Try them with a test cluster first.

Move all clusters of one set of roles together. To move only one cluster, first take its name out of `cluster_names` of the old set, and then give it a new set that trusts the new forge. Here the test matters most, because the cluster's file names the old set's deploy role as its creator. Never let two sets manage the same cluster.

1. Start no new runs on the old forge, and wait until its jobs are finished.
2. In `terraform/pipeline-trust`, change the set of roles from the old forge to the new one, and let an administrator apply it. The names of the roles stay the same. If this set created the old forge's OIDC provider in AWS, this apply deletes the provider. So first make sure that no other role or project uses it.
3. Compare the AWS account, the Region, the state bucket and the cluster's name with those of the old forge. They must be the same. Then start a plan on the new forge. For a cluster with an administrator's password, it must show no changes. A cluster with `sign_in` still trusts the old forge itself. Before its plan, put the new issuer and subjects into its file, and prepare the [emergency access](../setup/sign-in-without-a-password.md#when-the-pipeline-cannot-help). The plan then shows only this, in lines that begin with `Look:`.
4. Argo CD still reads the old repository. Put the new address into `repoURL` in `clusters/<cluster>/root-application.yaml`. For a private repository, put it also into the secret that `GITOPS_REPO_SECRET_ID` names, together with a read credential of the new forge. All clusters of the set share this secret. So once it has changed, run no bootstrap for a cluster whose `repoURL` still names the old repository.
5. Merge this, make a new plan, and release it even if it has no changes, because bootstrap gives Argo CD the new address. Keep the old repository until verify is green and the Application in the cluster names the new address.
