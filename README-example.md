# Commands, setup and removal

This page has the command for each step, from the first bucket to the removal of everything. If you are new here,
begin with [`README.md`](README.md). Terraform calls RHCS, Red Hat's provider, directly and without a module in
between, so your code shows every argument. The reasons behind each step stand in the article
[*Using GitLab or GitHub for Production CI/CD with AWS and OpenShift*](https://www.linkedin.com/pulse/using-gitlab-github-production-cicd-aws-openshift-knyazev-phd-sndkc).

Test the workflow in your own AWS account before you rely on it;
[`docs/design/demonstrated.md`](docs/design/demonstrated.md) shows what the design does on real clusters
and what to try yourself first. Replace every value in `<angle brackets>` and the example values that step 6 below lists.

## One command for each step

Run these commands in Bash. What you try in a terminal is also what the pipeline does, because both call the same
scripts. This set of commands, one for each lifecycle step, is the *contract* between the scripts and whoever calls them.
Behind each command stands `scripts/run.sh`, which the pipelines of both forges call directly.

The commands below name `demo`, whose API is private. For a first try with a public API, use `demo-public`
in its place, after you have [filled in its files](#choose-your-first-clusters-inputs):

```bash
# Purpose: the five lifecycle steps and the offline checks, as a person calls them.
# Common failure: calling terraform directly in a job. The laptop and the pipeline then differ.
make cluster.demo.plan        # make a plan, check it, save it in the state bucket under its checksum
make cluster.demo.apply       # fetch the plan with the checksum you name, and apply exactly that
make cluster.demo.bootstrap   # install OpenShift GitOps and hand the cluster to Git
make cluster.demo.verify      # read what was built, and change nothing
make cluster.demo.destroy     # remove the cluster, then ask AWS what is left
make check                    # every offline check; needs no credentials
```

Run each line by itself. If one stops, repair the cause before you run the next. Run `destroy` only when you want to remove the cluster.

`demo` is a folder under `clusters/`. To add a cluster, copy the folder and enter the new name in the
places that step 6 below lists.

To change a step, look into [`scripts/`](scripts/README.md): its page names the file behind each command.
[`terraform/`](terraform/README.md) explains the folders with the Terraform code. This page calls each of them a *root*, because
Terraform applies each one by itself. [What is where](README.md#what-is-where) names everything else.

## Run the offline checks

[The front page](README.md#run-the-offline-checks) has the commands. The two installers bring these versions,
and on a Mac you install them yourself: Terraform 1.15.4 (the code refuses 1.14), TFLint 0.66.0, Checkov 3.4.15, Gitleaks
8.30.1 and actionlint 1.7.12. The Mac needs Apple silicon, because the lock files have no checksums for Intel Macs.

Offline means no cloud sign-in and no cloud calls. Only after you have applied the roles from this folder does the check ask
for a sign-in; step 3 below says what to remove then. The machine still needs a route to the Terraform
registry, because every run asks it about the providers. The first `make check` downloads them for
each Terraform root (about 4 GB of disk in all). To share one download, create an empty directory first
and name it in `TF_PLUGIN_CACHE_DIR`.

## Before the first real run

You do this work once. After it, a new cluster needs a folder, its name in two lists, one apply of the
pipeline's roles by an administrator, and a released plan. An administrator does the steps outside the pipeline, from a terminal and with their own
sign-in. They give the pipeline its state bucket, secrets, AWS roles, billing alarm, settings and
runners.

- **On GitLab:** follow [`docs/setup/first-setup.md`](docs/setup/first-setup.md). It has the commands in order,
  from an empty project to the first saved plan. The steps below give the rules behind them.
- **On GitHub:** do only steps 1, 2 and 4 here. Then go on with
  [Setting it up, in order](docs/setup/github-form.md#setting-it-up-in-order). It sends you back here for
  steps 6 and 8.

Use the Terraform and the AWS CLI that `scripts/install-tools.sh` installs, or on a Mac the same version of
Terraform and a current AWS CLI. Install the
[`rosa` CLI](https://docs.aws.amazon.com/rosa/latest/userguide/getting-started-hcp.html) yourself.
For GitHub, also install `gh`. For GitLab, you need Podman or Docker to build the job image
(step 6), and a registry that your runners can pull from.

Prepare the following yourself, outside this repository. **Before the first plan**, you need:

- ROSA enabled in the AWS account and linked to your Red Hat organization.
- The account-wide roles for hosted control planes, created with
  `rosa create account-roles --hosted-cp --prefix "<account-role-prefix>"`.

**For the first plan**, ask your network team for the IDs of the private subnets and their zones.
**Before the first apply**, you also need the VPC itself, with its subnets and their tags.
[`docs/setup/network-prerequisites.md`](docs/setup/network-prerequisites.md#for-every-cluster) is the list for your network team.
Compare the subnet IDs with your VPC yourself, because a plan checks only their form.
[AWS: what a cluster's VPC needs](https://docs.aws.amazon.com/rosa/latest/userguide/getting-started-hcp.html)

1. **Create the state bucket** with `terraform/state-bucket/`. This root and
   `terraform/cost-guard/` keep their state in their own folder, and Git ignores it. Keep both
   state files: you need them to change or remove these resources, so never overwrite either
   folder as a whole.

   ```bash
   # Purpose: create the bucket. Read the plan that Terraform shows before you type yes.
   # Common failure: a bucket name that somebody else has. Names are unique across all AWS accounts.
   terraform -chdir=terraform/state-bucket init -lockfile=readonly &&
     terraform -chdir=terraform/state-bucket apply -var="region=<region>" -var="bucket_name=<state-bucket>"
   ```

2. **Store the Red Hat service accounts for plan and deploy** in AWS Secrets Manager. Each secret is
   JSON with exactly these keys: `{"client_id": "<client-id>", "client_secret": "<client-secret>"}`.

   - **The plan account** reads. A Red Hat organization administrator or User Access administrator
     gives it the role **OCM Cluster Viewer** and confirms that it has no write rights, also not
     through a default group.
   - **The deploy account** works for apply and destroy. It gets OCM Cluster Provisioner, OCM
     Cluster Editor and OCM Machine Pool Editor. These roles count for the whole Red Hat
     organization, not for one AWS account. If test and production share the organization, see
     [Red Hat's side of the separation](docs/operations/test-to-production.md#red-hats-side-of-the-separation).
   - **The names:** the default names are `red-hat-plan` and `red-hat-deploy`. If you choose others,
     set them in the trust root (`terraform/pipeline-trust/`, step 3) and in the pipeline: in the
     protected pipeline file on GitLab, in the repository's settings on GitHub. For a terminal, export them as `RED_HAT_PLAN_SECRET_ID` and
     `RED_HAT_DEPLOY_SECRET_ID`.
   - **Who reads them:** the plan role and the deploy role each read only their own secret. Bootstrap
     and verify need neither.

   Give the plan account its role before the first plan. Without the role, the first plan can still pass,
   because there is no cluster to read yet. Every later plan must read the cluster, which belongs to the
   deploy account, and Red Hat can refuse that. If a later plan stops there, correct the role of the plan
   account. Do not give the plan job the deploy account's credential.

   The role counts for the whole organization. Red Hat documents **Cluster Viewer** for a single cluster only
   for users, not for service accounts.
   [OCM roles and access](https://docs.redhat.com/en/documentation/red_hat_openshift_service_on_aws/current/discover-rosa_cluster_manager_overview) ·
   [Service-account access groups](https://docs.redhat.com/en/documentation/red_hat_hybrid_cloud_console/1-latest/pdfs/hcc-secure-pdf.pdf#page=35)

   **A third secret, only if your Git repository is private.** Argo CD reads the repository with it,
   so you need it before the first apply, not for a plan. It is JSON with the key `url` and the keys of
   exactly one way in. `url` must be the same address as `repoURL` in `root-application.yaml` (step 6),
   otherwise bootstrap keeps the credential that the cluster has:

   | Way in | Keys beside `url` | When it fits |
   |---|---|---|
   | A *deploy token* on GitLab, with only `read_repository` | `username`, `password` | the usual way on GitLab; replace it before it expires |
   | A fine-grained token on GitHub, for this one repository, with *Contents* read-only | `username` (yours), `password` | a first try; it belongs to a person, and Argo CD loses its access when this person leaves |
   | A [GitHub App](https://argo-cd.readthedocs.io/en/stable/user-guide/private-repositories/#github-app-credential) with *Contents* read-only | `githubAppID`, `githubAppInstallationID`, `githubAppPrivateKey` | a cluster that stays; Argo CD makes its own token for each hour, and the workers also need a way out to `api.github.com` |
   | A read-only deploy key | `sshPrivateKey` | a server that offers neither; `url` and `repoURL` are then the SSH address, and the workers need a way out on port 22 |

   The first block defines the command `store`. Then run one of the two blocks after it:

   ```bash
   # Purpose: store Argo CD's access as JSON. The secret part goes from the prompt or its file to AWS, never onto a command line.
   # Common failure: two ways in at once, such as an old password beside the App. Bootstrap refuses that.
   store() {
     aws secretsmanager create-secret --name "<secret-name>" --tags "Key=state-bucket,Value=<state-bucket>" \
       --secret-string file:///dev/stdin --query Name --output text
   }
   ```

   With a token:

   ```bash
   # Purpose: ask for the user name and the token, and store both.
   # Common failure: a token that may also write. Argo CD only reads.
   (
     set -eo pipefail
     read -rp "User name: " user; read -rsp "Token: " token; echo
     printf '%s\n%s\n' "$user" "$token" |
       jq -Rn --arg url "https://<git-host>/<group>/<project>.git" '{url: $url, username: input, password: input}' | store
   )
   ```

   With a GitHub App:

   ```bash
   # Purpose: store the App's key with its two numbers.
   # Common failure: the key's file stays on your disk. Delete it afterwards.
   (
     set -eo pipefail
     jq -n --arg url "https://github.com/<owner>/<repository>.git" --arg githubAppID "<app-id>" \
       --arg githubAppInstallationID "<installation-id>" --rawfile githubAppPrivateKey "<key-file>.pem" '$ARGS.named' | store
   )
   ```
   - **Name the secret in two places before the first apply.** The first is `gitops_repo_secret_name` in
     the values of the trust root (step 3). The secret must exist by then; if the roles exist already,
     apply the trust root again. The second is the pipeline. On GitLab, take the "# " away from the line
     `- export GITOPS_REPO_SECRET_ID=<secret-name>` in the job `bootstrap` of `ci/lifecycle.gitlab-ci.yml`;
     a project variable is refused. On GitHub, it is the repository variable `GITOPS_REPO_SECRET_ID`.
     Choose a name without digits, because Gitleaks can take one with digits for a credential.
   - If you forget one of the two, you notice it only when the cluster costs money already: bootstrap
     waits 15 minutes for Argo CD and then fails.
   - **If the project becomes public,** write `none` in the place of the name. The next bootstrap then
     removes the credential from the cluster. If the name is only missing, bootstrap removes nothing and
     stops, so a lost setting does not cut Argo CD off from Git.
   - **To replace the credential, or to change to another way in,** define `store` like this, and run one of
     the two blocks above again:

     ```bash
     # Purpose: a new value under the same name. create-secret refuses a name that exists.
     store() {
       aws secretsmanager put-secret-value --secret-id "<secret-name>" \
         --secret-string file:///dev/stdin --query Name --output text
     }
     ```

     If `url` changes too, from HTTPS to SSH, first merge the new `repoURL`. In every case, start a pipeline for each
     cluster and release its plan, even if it shows no changes, because only then does bootstrap run.
     Bootstrap also takes the old keys out of the cluster. Only then revoke the old access.
   - **A deploy key on a server of your own:** Argo CD knows only servers such as `github.com` and
     `gitlab.com`. So the first bootstrap fails. Then add the server's line from `ssh-keyscan` (with `-p <port>` if the server
     does not use port 22), compared with the key on the server, to the ConfigMap `argocd-ssh-known-hosts-cm` in the namespace
     `openshift-gitops`, and run bootstrap again. A rebuilt cluster needs the line again.

3. **Create the pipeline's roles** with `terraform/pipeline-trust/`, the *trust root*. It creates
   the *role set*: the roles plan, deploy and access. Its state goes into the state bucket, under
   a key outside `clusters/` and `plans/`, so that the pipeline's roles cannot read it and the rule
   for old plans does not delete it:

   ```bash
   # Purpose: give the roles' root a state object of its own in the state bucket.
   # Common failure: a key under plans/. The bucket removes that object after a day.
   terraform -chdir=terraform/pipeline-trust init -lockfile=readonly \
     -backend-config="bucket=<state-bucket>" -backend-config="region=<region>" \
     -backend-config="key=admin/pipeline-trust/<role-set-name>.tfstate" \
     -backend-config="use_lockfile=true"
   ```

   Write `terraform/pipeline-trust/trust.tfvars` with the block for your forge:

   ```hcl
   # Purpose: who may use the pipeline's roles, and for which clusters. It holds no secret.
   # Common failure: calling this file terraform.tfvars. The tests load that name too, and "make check" goes red.
   region              = "<region>"
   cluster_names       = ["demo"]
   state_bucket        = "<state-bucket>"
   account_role_prefix = "<account-role-prefix>"

   # For a private repository, the third secret of step 2:
   # gitops_repo_secret_name = "<secret-name>"

   # Only if this AWS account already has an identity provider for your forge:
   # oidc_provider_arn = "<arn-of-the-identity-provider>"

   gitlab = {
     host    = "<gitlab-host>"
     subject = "project_path:<group>/<project>:ref_type:branch:ref:main:ref_protected:true"
   }

   # Or, for GitHub. "gh api repos/<owner>/<repo>" shows the two numeric IDs.
   # github = {
   #   repo_claim = "<owner>@<owner-id>/<repo>@<repo-id>"
   #   repository = "<owner>/<repo>"
   # }
   ```

   Run `terraform -chdir=terraform/pipeline-trust apply -var-file=trust.tfvars`. The first time, the
   plan must only add. If it wants to change roles, another project uses this state key already, and
   a yes would take its roles away: answer no, and choose another `name` and key. The apply prints the
   ARNs of the roles. The ARN of the deploy role becomes `creator_arn` in step 6, because Red Hat records
   that role as the cluster's owner. `variables.tf` lists all inputs with their defaults, including
   the secret names of step 2. Commit `trust.tfvars`, so that changes to it are reviewed. Before
   you run `make check` again, remove `terraform/pipeline-trust/.terraform`; otherwise the check asks
   for an AWS sign-in. `terraform test` tests this root without an AWS account.

   **One identity provider for each forge.** An AWS account can hold only one for the same address.
   If yours has one already, name it in `oidc_provider_arn`. Terraform then only reads it. If one of
   the pipeline's audiences is missing there, Terraform names it and stops before it creates a role. Add
   the missing audiences to the provider's client ID list yourself, and leave the entries that are
   there. If somebody keeps that provider with Terraform, ask them to add the audiences in their code.
   Otherwise their next apply takes yours out again. Before you remove an audience later, check which pipelines rely on it.

   **More than one role set:**

   - Use one role set for each forge, and give every further set its own `name`.
   - Never name the same cluster in two role sets. State keys, administrator secrets and the clusters'
     identity providers go by the cluster's name (saved plans are kept apart as
     `plans/<role-set>/<cluster>/<checksum>/`).
   - If you change `name` from `cluster-lifecycle`, set `ROLE_SET_NAME` in the pipeline to match. On
     GitHub that also changes the audiences. On GitLab, change the five `aud:` lines in
     `ci/lifecycle.gitlab-ci.yml` too, or AWS refuses the sign-in.
   - One role set takes at most four clusters, and [fewer with long names](docs/reference/roles-in-detail.md#limits-to-plan-for).
     For the fifth cluster, create a second role set:
     [`docs/setup/several-accounts.md`](docs/setup/several-accounts.md) has the steps for GitLab, and
     on GitHub each set needs its own copy of the repository.

4. **Create the billing alarm** with `terraform/cost-guard/` in the account that pays. First switch
   on billing alerts in that account's billing preferences, because the alarm has no data without
   them. Then run `terraform -chdir=terraform/cost-guard init -lockfile=readonly` and
   `terraform -chdir=terraform/cost-guard apply -var="monthly_limit_usd=<limit>"`. Subscribe an email
   address to the topic in `topic_arn`, in `us-east-1`, and confirm the subscription. The alarm is
   always called `aws-bill-above-limit`, and AWS overwrites an alarm of that name without a word. So
   look first whether the account has an alarm or a topic of this name
   ([the commands](docs/setup/first-setup.md#the-billing-alarm)).

5. **Set the forge's settings.** On GitHub, set the template for the OIDC subject as
   `docs/setup/github-form.md` describes. On GitLab Community Edition 19.6, set these fields through
   the Projects API while the project is still empty, and read them back with
   `GET /projects/:id` before you push a pipeline file. `docs/setup/first-setup.md` has the calls and
   sets the other fields at the same time:

   | Projects API field | Required value |
   |---|---|
   | `ci_id_token_sub_claim_components` | `["project_path","ref_type","ref","ref_protected","deployment_tier"]` |
   | `ci_pipeline_variables_minimum_override_role` | `no_one_allowed` |
   | `forking_access_level` | `disabled` |
   | `protect_merge_request_pipelines` | `false`; a new project has `true` |

   **The subject** is the line in a job's token that says which project and branch the job comes
   from. AWS compares it character for character.

   - `gitlab.subject` in the trust root is the subject of a job on the protected default branch, for
     example `project_path:group/project:ref_type:branch:ref:main:ref_protected:true`. The plan role
     and the access role accept exactly this line. A token with `ref_protected:false` opens none of
     the roles.
   - For the deploy role, Terraform appends `:deployment_tier:production`. Only apply and destroy
     name the environment `cluster-lifecycle` with the tier `production`, a label that GitLab puts
     into the token. The first of these jobs creates the environment.
   - Before the first apply, compare the subjects of a plan job and a deploy job with these lines. The
     test jobs in [`docs/setup/forge-settings.md`](docs/setup/forge-settings.md) print them.
   - AWS checks the tier but trusts the code on the protected branch to set it. It does not see
     which runner or which job asked. So the protection of the branch and the separation of the
     runners must stay in place.

   **Forks:** keep forking disabled, and also turn off
   `ci_allow_fork_pipelines_to_run_in_parent_project`, which is on in a new project. Cancel fork
   pipelines that are still open in the parent project. The token of a fork's merge request names
   the fork, so AWS refuses it, but such a pipeline could still use the project's runners and variables.

   **Starting a run:** lifecycle jobs start only on the protected default branch, through *New
   pipeline* (`web`) or the Pipelines REST API with a sign-in (`api`), and with the field `cluster`
   filled in. Pushes, triggers, schedules, child pipelines and merge requests cannot start them. Plan
   and apply ask GitLab for the newest commit with the short-lived job token, which Git sends only
   to the reviewed HTTPS address, project path and user `gitlab-ci-token`. Use the project's
   canonical HTTPS address, and leave the predefined job token as GitLab sets it.

   **Variables:** `scripts/gitlab-guard.sh` stops a lifecycle job that inherits a variable it does
   not know. It allows only `CI`, `CI_*`, `GITLAB_*`, `FF_*`, `RUNNER_TEMP_PROJECT_DIR`,
   `RUNNER_ALLOW_HTTP2`, `HOME`, `PATH`, `HOSTNAME`, `PWD`, `OLDPWD`, `SHLVL`, `LANG`, `LC_*` and
   `container`, which Podman sets. Even before Bash starts, the image's entrypoint refuses
   `BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS` and `PS4`. So remove what your site adds, such as proxy
   settings, the `KUBECONFIG` of GitLab's agent or extra variables in the image. If a job needs one of
   them, set it in the reviewed pipeline file, after the guard. The check of the Git ref still runs
   in a clean environment. The guard also compares GitLab's predefined project and branch with the
   values in the pipeline file, but it cannot tell where a matching value came from. That is why
   nobody may be allowed to type pipeline variables.

   **People:** Maintainers of the project or its groups, Owners of its groups and the instance's
   administrators can all change branches, runners or settings. Each of them can therefore reach the
   deploy role. Give these roles only to people whom you trust with the clusters.

   **Runners:** lock each protected runner to this project and turn off *Run untagged jobs*. Use one
   runner for the tag `lifecycle` and another for `cluster-access`. Their workers should be
   single-use: a new virtual machine for each job, so no checkout, home directory or cache reaches the next
   job. On the Docker executor, allow jobs to override the entrypoint, and keep a `cache_dir` only on
   a machine that ends with the job. `clear-docker-cache` cleans unused volumes, but does not make a
   shared machine single-use. For a private API on GitHub, start a new machine for every job,
   without an AWS role of its own and without the credential that registers runners. The pipeline is
   written for GitLab 19.6. The lifecycle jobs also work with GitLab 18.10.8 and GitLab Runner 18.10.0.

   [GitLab 19.6 ID token subjects](https://gitlab.com/gitlab-org/gitlab-foss/-/blob/v19.6.3/doc/ci/secrets/id_token_authentication.md) ·
   [GitLab 19.6 subject construction](https://gitlab.com/gitlab-org/gitlab-foss/-/blob/v19.6.3/lib/gitlab/ci/jwt_v2.rb#L78-90) ·
   [Projects API](https://gitlab.com/gitlab-org/gitlab-foss/-/blob/v19.6.3/doc/api/projects.md#update-a-project) ·
   [Fork merge-request pipelines](https://docs.gitlab.com/ci/pipelines/merge_request_pipelines/#run-pipelines-in-the-parent-project) ·
   [Docker executor storage](https://docs.gitlab.com/runner/executors/docker/#persistent-storage)

### Choose your first cluster's inputs

On GitHub, do steps 6 and 8, and then go back to step 3 of
[Setting it up, in order](docs/setup/github-form.md#setting-it-up-in-order), before you push your changes.
The runner of step 7 comes there in step 5.

6. **Replace the placeholders** in `cluster.tfvars` and `root-application.yaml`, inside
   `clusters/demo/` or `clusters/demo-public/`. For `demo-public`, also add its name to the
   pipeline's cluster list and to `cluster_names`. On GitLab, replace the job image in both
   `.gitlab-ci.yml` and `ci/lifecycle.gitlab-ci.yml`; on GitHub only, leave both files as they are.

   - **The version:** `rosa list versions --hosted-cp` shows the available ones. For a first
     cluster, take the newest one of the channel `stable-4.22`, with which the example works on both forges.
   - **A copied cluster folder** needs the new name as the folder's name, in `cluster_name`, and in
     `path` in `root-application.yaml`.
   - **Let the first plan check your values,** because `make check` passes while placeholders are left.
     The plan stops at each value of `cluster.tfvars` that cannot be right. For
     `root-application.yaml` it only prints a line, when the file still has the example's address or
     names the folder of another cluster. Look for that line before you release the apply. Check
     `trust.tfvars` and the forge's files yourself.

   **The job image on GitLab.** One image serves both files. [The first setup](docs/setup/first-setup.md#5-build-the-job-image)
   has its Dockerfile, and shows how you build, push and pin it. By default, a job may pull only from
   its own project's registry; another project must first allow it. The quality gate does not see a
   wrong image address in `ci/lifecycle.gitlab-ci.yml`; the plan job then fails before its script starts.

   **The GitLab files** also hold example values without angle brackets: the project address in
   `.gitlab-ci.yml`, and in `ci/lifecycle.gitlab-ci.yml` the region `us-east-1`, bucket
   `example-rosa-state`, role set `cluster-lifecycle` and AWS account `123456789012`. Replace them with
   yours, and enter your default branch and the audiences of the trust root.
   [`docs/setup/first-setup.md`](docs/setup/first-setup.md) lists every line.

   **A new cluster:** add its name to the dispatch forms in `plan.yml`, `apply.yml` and `destroy.yml`
   on GitHub, or to the `cluster` input on GitLab. Also add it to `cluster_names` in the trust root,
   which an administrator then applies.

   **The limits:** so that a typing mistake does not run up the bill, `scripts/plan.sh` holds the largest
   number of workers and the allowed instance types. A variable can only lower the number or shorten the list. `tests/lifecycle/` checks both, so
   change the script and its tests together.

   Keep `clusters/demo/` and the pipeline files of both forges, because the tests read them. Each
   forge ignores the other's files.
7. **Give a private cluster a runner first.** `clusters/demo/` sets `private = true`; skip this step
   for `clusters/demo-public/`, which has a public API. Set up the runner inside the VPC before the
   first apply: the `cluster-access` runner on GitLab, or the starter in `terraform/github-runner` on
   GitHub (`docs/setup/github-form.md` shows the ways to start one). Without it, the apply creates a cluster
   that costs money, and bootstrap fails because it cannot reach the private API.
8. **Choose the subnets before you create the cluster,** because nobody can change them afterwards.

   - Give one entry in `private_subnet_ids` for each zone that has workers, with the zones' names in
     the same order.
   - For a private API and ingress, keep `private = true` and leave out `public_subnet_ids`.
   - For a public API and ingress, set `private = false` and give `public_subnet_ids`, one in each of
     these zones.
   - In both cases, the workers stand only in the private subnets. Their first number is the number
     of these subnets times `workers_per_zone`.
   - Set `machine_cidr` to the IPv4 range of your VPC, or leave it out for Red Hat's default. RHCS
     1.7.14 accepts it only when the cluster is created.

   [ROSA HCP public networking](https://docs.aws.amazon.com/rosa/latest/userguide/getting-started-hcp.html) ·
   [ROSA HCP private networking](https://docs.redhat.com/en/documentation/red_hat_openshift_service_on_aws/current/install-create_a_private_cluster)

**From a terminal,** first export `AWS_REGION`, `STATE_BUCKET`, `STATE_REGION` and the secret's name
from step 2. Plan and apply run only from the newest commit on `main` of the remote `origin`, and
only if the files below `terraform/`, `clusters/` and `scripts/` are committed. Apply also needs
`PLAN_SHA256` from the plan's output, and destroy needs `CONFIRM="destroy demo"`.

**The first run:** start the plan, read it, then release the apply. The cluster costs money from the
first apply until a destroy has passed its check for leftovers. Practice the destroy on a test
cluster and read the end of its log. Delete protection is on by default and blocks a destroy, so set
`delete_protection = false` in `cluster.tfvars` before you create a test cluster
(`clusters/demo-public/` has it already). The article's Conclusion suggests an order that begins with
the steps that cost nothing.

### Recover a partial create

A cluster whose create ended with an error is not always lost: if Terraform's state holds it, you can
finish it and keep it. The RHCS provider waits up to 60 minutes for the cluster and up to 60 more for
the workers. If that is not enough, the apply fails with "finished with the error" and the state that
the cluster has at that moment. Terraform has stopped waiting, but Red Hat may still finish the cluster.

1. Start no other pipeline, and make sure that the job has ended. A job that was killed has left its lock on the state:
   [take it away](docs/operations/removing-a-cluster.md#a-create-that-was-cut-off) first.
2. Signed in with `rosa` to the cluster's Red Hat organization, find the cluster in `rosa list clusters --all`. Look at it by its
   internal ID and make sure that it belongs to your Red Hat organization and AWS account.
3. Point `terraform/cluster/` at this cluster's state, with the command `terraform init -reconfigure` in
   [From a terminal](docs/operations/removing-a-cluster.md#from-a-terminal). Otherwise the next commands change the
   state of the cluster for which the folder was used last. Then look for
   `rhcs_cluster_rosa_hcp.this` in the output of `terraform -chdir=terraform/cluster state list`.

What you find there decides the next step:

- **The state holds the cluster: finish it.** Wait until Red Hat reports the cluster as `ready`, and start a
  new plan. If this plan calls the cluster *tainted* and would replace it, Terraform has marked it after the
  failed apply, and the plan gate refuses the plan. Only then run
  `terraform -chdir=terraform/cluster untaint rhcs_cluster_rosa_hcp.this`, and start one more plan. It must
  keep the cluster and only create what is still missing. The administrator's password stays in the state.
- **The state does not hold it: delete it, and create it again.** The job was killed while Terraform was still
  waiting. The provider writes the cluster into the state only after its waits, so a new plan would
  create a second cluster. The plan and apply jobs stop as soon as Red Hat lists the first one; until then,
  release no plan. Delete the partial cluster first, because the destroy job refuses to run while it stands
  ([`docs/operations/removing-a-cluster.md`](docs/operations/removing-a-cluster.md#a-create-that-was-cut-off)).
  Do not use `terraform import`: import cannot bring back
  `create_admin_user` or the administrator password, and afterwards the plan gate and the provider
  refuse every change. For the same reason, the pipeline manages only clusters that it has created
  itself. If you have a cluster already, create a new one beside it and move the applications.

Try both ways on a test cluster before you depend on them, above all deleting and creating again.

To delete a partial cluster directly, sign in with `rosa` to the cluster's Red Hat organization. If delete protection is on, switch
it off with `rosa edit cluster --cluster "<cluster-id>" --enable-delete-protection=false`, and read the
setting with `rosa describe cluster`, even if the command has ended with an error. Then run
`rosa delete cluster --cluster "<cluster-id>" --watch`. Red Hat needs the roles and the OIDC provider for
this, so wait until it no longer lists the cluster. Only then run the destroy job, which removes the
rest and empties Terraform's state.
[RHCS import implementation](https://github.com/terraform-redhat/terraform-provider-rhcs/blob/v1.7.14/provider/clusterrosa/hcp/resource.go#L2224-L2229) ·
[ROSA HCP deletion](https://docs.redhat.com/en/documentation/red_hat_openshift_service_on_aws/current/install-rosa_hcp_deleting_cluster)

### Remove everything again

In this order, nothing of the example stays behind that costs money or still lets a pipeline sign in.
Most steps need something that a later step removes. If you stopped after a
plan and no cluster exists, begin with step 2.
On GitLab, `scripts/remove-setup.sh` does steps 2 to 5 and deletes the secrets of step 6, with a check before
each ([how](docs/setup/first-setup.md#remove-the-setup-again)). On GitHub, follow them by hand.

1. Destroy every cluster through its pipeline. If its delete protection is on, first merge, plan
   and apply `delete_protection = false` in `cluster.tfvars` (the plan account needs read access
   to plan that change). Then run destroy, and make sure that
   Terraform's state, Red Hat and AWS show nothing of the cluster any more.
2. If you have made the starter for private clusters on GitHub, remove it first
   ([how](docs/setup/github-form.md#remove-the-starter)), because its state is in the state bucket.
   Then remove the role set, with the state and the values with which you created it. If this state also
   holds the OIDC provider, remove only the roles now, because another pipeline may still sign in through
   the provider. Without the provider in this state, leave out `-target`:

   ```bash
   # Purpose: remove the three roles with their policies, and keep the identity provider for step 3.
   # Common failure: saying yes to a plan that names aws_iam_openid_connect_provider.
   terraform -chdir=terraform/pipeline-trust destroy -var-file=trust.tfvars -target=aws_iam_role.this
   ```

3. Look which pipelines still use the OIDC provider and its audiences. If the provider was there before
   this example, take out only the audiences that the example added and that nobody uses any more. If
   the example created it, destroy it from the state of the role set that owns it, once no pipeline
   uses it.
4. Destroy `terraform/cost-guard/` from its local state.
5. Remove the state bucket. With it goes the last trace of a cluster in AWS, so first make sure that every
   state in it is empty and that Red Hat lists no cluster of this setup any more. A cluster is
   this setup's if `rosa describe cluster --cluster "<name>" --output json` shows its deploy role as `rosa_creator_arn`.
   Nothing may write to the bucket now. Keep a copy of what your company must retain. Take `prevent_destroy` out of `aws_s3_bucket.state` with a
   reviewed change. Delete all object versions and delete markers, and check that the bucket is
   empty. Then destroy it from the local state in `terraform/state-bucket/`, after you have read
   the plan.
   [Emptying a versioned S3 bucket](https://docs.aws.amazon.com/AmazonS3/latest/userguide/empty-bucket.html) ·
   [Terraform prevent_destroy](https://developer.hashicorp.com/terraform/language/meta-arguments/lifecycle#prevent_destroy)
6. Delete the secrets of step 2 of the setup and both Red Hat service accounts. They go last, because the removal of the
   role set reads the secrets, and the question to Red Hat needs an account.

If you keep the repository on GitHub, also disable its three lifecycle workflows and delete the variables that you have
set for them. Without the roles, these workflows can no longer sign in to AWS.

## What the offline checks leave open

A green check does not mean that a cluster will come up. [The quality gate, step by step](docs/reference/quality-gate.md)
explains what each check finds, and [`tests/`](tests/README.md) names the tests behind it.

`make check` does not compare the GitLab files with GitLab's published schema, or the Kubernetes
manifests with theirs. If you change these files, do that yourself. GitLab's schema does not check the
keys of the inputs.

Offline checks never sign in to AWS, Red Hat, GitHub or GitLab. What the forge does at run time and a
missing IAM permission show only in a live run, so try the pipeline on a test cluster first. If a run
stops, begin with the deploy role's tag conditions. [`docs/design/demonstrated.md`](docs/design/demonstrated.md#try-these-first-in-your-own-environment)
lists what to try first.

## Versions

Begin with these versions, because the tests and the messages in the guides belong to them: Terraform
1.15.4, RHCS provider 1.7.14, AWS provider 6.75.0, AWS CLI 2.36.8 and `oc` 4.22.9. Lock
files include provider checksums for `linux_amd64`, `linux_arm64` and `darwin_arm64`. Bootstrap tracks the
`gitops-1.22` channel of the OpenShift GitOps Operator.
