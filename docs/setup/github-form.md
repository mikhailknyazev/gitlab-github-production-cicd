# The pipeline on GitHub

This page shows how you run the same design on GitHub, with GitHub's own runners. The main difference to GitLab: plan and apply are two separate runs, and a person reads the plan between them. A private repository on GitHub Free has fewer protection rules, so give write access to few people there. This page names the protections that you can still use.

## What takes the place of each part of GitLab CI

The table shows where you find each part of the GitLab pipeline on GitHub.

| | GitLab CI | GitHub Actions |
|---|---|---|
| Files | one `.gitlab-ci.yml`, which can include others | one file for each *workflow* in `.github/workflows/`; one event can start several |
| Order of the jobs | stages, or `needs` | `needs` |
| Steps of a job | commands | commands and *actions*; pin each action by its commit, because a tag can be moved |
| Shared code | `include`, hidden jobs and `extends` | actions for single steps, *reusable workflows* (`workflow_call`) for whole jobs |
| Start by hand | *New pipeline* with typed inputs | *Run workflow* with typed inputs (`workflow_dispatch`) |
| A pause for the approval | a manual job inside the pipeline | an environment with required reviewers; for a private repository, that needs Enterprise |
| Who may start a run on `main` | people who may push or merge to the protected branch | on GitHub Free, everyone with write access; a workflow execution policy can narrow that where GitHub offers it (below) |
| Runners | chosen by tag; a *protected* runner serves only protected branches and tags | GitHub's own, chosen by label; a self-hosted runner takes every job that names its label, from any branch |
| Settings and secrets | *protected* and *masked* CI/CD variables | variables and masked secrets, for the repository or for an environment |
| Several runs at once | `resource_group`: the jobs wait in a queue | `concurrency`: one run is active and one waits; a third takes the place of the waiting one |
| ID tokens | `id_tokens` in the job, with the audience | `permissions: id-token: write` in the job; the action that signs in to AWS asks for the audience |

This design keeps its settings in the repository's variables, not in *environments*, which are GitHub's sets of variables, secrets and rules for one deployment target. By GitHub's documentation, a private repository gets environment secrets and variables only with a paid subscription (the article's Part 8).

## Sign-in to AWS: each role accepts only its own workflow files

With this sign-in, GitHub stores no AWS key, and a run of `plan.yml` can never take the role that changes clusters. A job on GitHub gets an ID token if it has `permissions: id-token: write`. That gives it no right to write to the repository. The action `aws-actions/configure-aws-credentials` then signs in to AWS with the token. GitHub's issuer, `token.actions.githubusercontent.com`, is public and always the same. With a GitLab server of your own, you publish and keep this address yourself (Parts 4 and 7).

AWS compares the token's *subject*, the line that says where the job comes from, with the trust policy of the role. By default, every job on `main` has the subject `repo:<owner>/<repo>:ref:refs/heads/main`, whichever workflow file it comes from. Jobs with an environment, a pull request or a tag have other defaults. AWS could then not tell `plan.yml` from `apply.yml`, and it cannot check the claim `workflow_ref`, which names the file. So put this claim into the subject. GitHub builds the subject from a template of the repository, which you set through the REST API. First look what is there. If the answer says `"use_default": false`, somebody has set a template already: write it down, and ask who signs in with it before you go on.

```bash
gh api "repos/<owner>/<repo>/actions/oidc/customization/sub"
```

```bash
# Purpose: put the workflow file into the subject of every ID token of this repository, and read it back.
# Common failure: a repository whose other workflows sign in to a cloud already. Their subject changes too, and
# their roles refuse them. The same happens to this pipeline while its roles do not expect the new subject yet.
(
  set -eo pipefail
  gh api --method PUT "repos/<owner>/<repo>/actions/oidc/customization/sub" \
    -F use_default=false -f 'include_claim_keys[]=repo' -f 'include_claim_keys[]=ref' -f 'include_claim_keys[]=workflow_ref'
  gh api "repos/<owner>/<repo>/actions/oidc/customization/sub" |
    jq -e 'select(.use_default == false and .include_claim_keys == ["repo", "ref", "workflow_ref"])'
)
```

Each role then accepts only its own workflow:

- **The plan role:** `plan.yml`.
- **The deploy role:** `apply.yml` and `destroy.yml`. The claim `job_workflow_ref` must also say that the job itself is in one of these two files.
- **The access role:** `apply.yml`, because bootstrap and verify start from there. The claim `job_workflow_ref` must name `cluster-access.yml`, the reusable workflow with these two jobs.

So a token from bootstrap or verify never opens the deploy role, whatever audience it asks for.

**Give write access to few people.** The subject names the file on `main`, not its content and not whether somebody has reviewed it ([what this means](#four-checks-between-a-run-and-your-cluster)).

**If you change the template later,** sign-ins fail until the template and the trust policies match again. The simple way is to change both one after the other and to start no run in that time. If the pipeline must stay usable, let an administrator first allow both subjects in the trust policies. AWS then accepts both for a while, so remove the old one after a run with the new one.

**You can add more conditions in AWS.** `repository_id` is a useful extra lock on the repository. `actor_id`, the number of the account that started the run, gives you a list of deployers that people with write access cannot change. Keep the guard step (below) also with `actor_id`, because GitHub does not document which person the token of a re-run names.

This is the plan role's full trust policy for GitHub, as `terraform/pipeline-trust/trust.tf` creates it:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "GitHubActions",
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::<account-id>:oidc-provider/token.actions.githubusercontent.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "token.actions.githubusercontent.com:aud": "urn:cluster-lifecycle:plan",
          "token.actions.githubusercontent.com:sub": "repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/main:workflow_ref:<owner>/<repo>/.github/workflows/plan.yml@refs/heads/main"
        }
      }
    }
  ]
}
```

*Repositories that were created, renamed or transferred on GitHub.com after 15 July 2026 have the numeric IDs in the subject, as shown here. Older repositories send `repo:<owner>/<repo>` unless they opted in, and so does GitHub Enterprise Server. Use exactly the string that your repository sends.*

GitHub hides a value in the log after a script has registered it with `::add-mask::`. The scripts do this for the Red Hat secret and the cluster administrator's password. In AWS CloudTrail, the name of the session holds the run's ID and the number of the attempt.

**Advanced aspects:**

- **A wildcard in the subject opens the role to unreviewed code.** `repo:<owner>/<repo>:*` trusts every branch, tag and pull request. AWS refuses only the worst case, a condition for GitHub's issuer in which the subject is nothing but a wildcard. So always write the full subject.
- **A new name locks the pipeline out.** The subject and `workflow_ref` contain the repository's name. After a rename or a transfer, AWS therefore refuses every run, also a destroy, until an administrator has changed the trust policies. Choose a time when no run is under way.
- **An AWS account can hold only one identity provider for GitHub,** and another team may have created it already. Then ask them, before you create the roles, to add this pipeline's three audiences to it and to keep those that are there. Step 3 of [the example's setup](../../README-example.md#before-the-first-real-run) shows where you enter its ARN.
- **If apply and destroy can suddenly no longer sign in,** look first whether their token still has the claim `job_workflow_ref`. GitHub documents it only for reusable workflows, but in this example ordinary jobs get it too. If it is gone, do not just take the condition out, because bootstrap and verify start from `apply.yml` too, and could then take the deploy role. Find another claim that tells these jobs apart.

## The workflows: a person reads the plan before apply starts

A private repository on GitHub Free cannot hold a run until somebody approves it, so plan and apply are two runs:

```mermaid
%%{init: {
  "theme": "base",
  "themeVariables": {
    "primaryColor": "#1e40af", "primaryTextColor": "#1e293b", "primaryBorderColor": "#1e3a8a",
    "secondaryColor": "#047857", "secondaryTextColor": "#1e293b", "tertiaryColor": "#7c3aed",
    "tertiaryTextColor": "#1e293b", "lineColor": "#475569", "textColor": "#1e293b",
    "mainBkg": "#f8fafc", "nodeBorder": "#64748b", "titleColor": "#1e293b",
    "clusterBkg": "#f1f5f9", "clusterBorder": "#94a3b8",
    "edgeLabelBackground": "#f1f5f9", "fontSize": "13px",
    "actorBkg": "#f1f5f9", "actorTextColor": "#1e293b", "actorBorder": "#64748b",
    "actorLineColor": "#94a3b8", "signalColor": "#475569", "signalTextColor": "#1e293b",
    "labelBoxBkgColor": "#f1f5f9", "labelBoxBorderColor": "#94a3b8", "labelTextColor": "#1e293b",
    "loopTextColor": "#1e293b", "noteBkgColor": "#f1f5f9", "noteTextColor": "#1e293b",
    "noteBorderColor": "#94a3b8", "sequenceNumberColor": "#ffffff"
  },
  "flowchart": {"nodeSpacing": 22, "rankSpacing": 34, "wrappingWidth": 300}
}}%%
flowchart TB
    classDef person fill:#b45309,stroke:#92400e,color:#fff,rx:8,ry:8
    classDef pipe fill:#1e40af,stroke:#1e3a8a,color:#fff,rx:8,ry:8
    subgraph PLAN ["Run 1: plan.yml"]
        direction LR
        START["Start the plan"]:::person --> PL["Guard, then plan role<br/>at most 15 minutes"]:::pipe --> READ["Read plan, gate<br/>and checksum"]:::person
    end
    subgraph APPLY ["Run 2: apply.yml"]
        direction LR
        AP["Apply: deploy role<br/>at most 160 minutes"]:::pipe --> BS["Bootstrap: access role<br/>at most 100 minutes"]:::pipe --> VE["Verify: access role<br/>at most 45 minutes"]:::pipe
    end
    subgraph DESTROY ["Later: destroy.yml"]
        direction LR
        ASK["Start destroy and type<br/>the confirmation"]:::person --> DE["Guard, then deploy role<br/>at most 170 minutes"]:::pipe
    end
    PLAN -->|"reviewed checksum"| APPLY
    APPLY ~~~ DESTROY
```

*Nothing happens after run 1 until a person starts run 2 with the checksum. This start is the approval.*

The files are in `.github/workflows/`. A person starts plan, apply and destroy by hand and types their inputs. Apply also calls the workflow `cluster-access.yml`. Do not put plan and apply into one file: the plan would then run in a workflow that the deploy role trusts.

- **Plan (`plan.yml`)** has the plan role for one hour. It calls the same script as `make` and saves the plan in S3 under its checksum. After a plan that passed, the run's summary shows the plan gate's verdict and `plan_sha256`; a refusal is only in the job's log. The job's log shows the gate's report, the checksum and the changes that Terraform proposes, but neither the plan file nor its JSON form. Terraform hides only values that are marked as sensitive.
- **Apply (`apply.yml`)** takes `cluster` and `plan_sha256`, and applies only the plan with that checksum. Then it calls `cluster-access.yml`, which runs bootstrap and verify with the access role (Part 6).
- **Destroy (`destroy.yml`)** is a workflow of its own, so you can also start it after a failed apply. You must type `destroy <cluster-name>` into the field `confirm` (Part 2).
- **The commit check** in plan and apply stops a run whose commit is no longer the newest one on `main` (Part 5).

```yaml
# Schematic: the apply job of run 2. It never plans; it applies the plan that a person named.
jobs:
  apply:
    runs-on: ubuntu-24.04
    timeout-minutes: 160 # two 60-minute provider waits and setup, below the three-hour session
    permissions: {contents: read, id-token: write}
    env: {CLUSTER: "${{ inputs.cluster }}", PLAN_SHA256: "${{ inputs.plan_sha256 }}"}
    steps:
      # Left out here: checkout, guard, pinned tools, region, and GH_TOKEN for the commit check
      - uses: aws-actions/configure-aws-credentials@dc15517bef6b1d2dbba9c6871a971c61ecfbc08e # v6.3.2
        with:
          role-to-assume: ${{ vars.DEPLOY_ROLE_ARN }}
          audience: urn:${{ vars.ROLE_SET_NAME || 'cluster-lifecycle' }}:deploy # selects the deploy role (the article's Part 4)
          role-duration-seconds: 10800
      - run: scripts/run.sh "$CLUSTER.apply" github # stops unless a saved plan has this checksum
```

Something can change between plan and apply. These checks of Part 5 notice most of it:

- **The scripts** refuse a checksum that is wrong or belongs to another cluster, and a commit that is no longer the newest, also when somebody re-runs an old apply.
- **Terraform** refuses a saved plan if the state has changed since.

Make no change outside the pipeline between plan and apply. Nothing notices such a change if it leaves Terraform's state as it was.

### When a saved plan expires

Apply refuses a plan that is older than eight hours. [`plan-and-apply.md`](../operations/plan-and-apply.md#when-apply-refuses-the-plan) shows how to set a shorter time, and what to do when apply refuses a plan or fails halfway.

**Old plans go away by themselves.** S3 deletes an unused plan after a day; AWS can take longer. After a successful apply, the script deletes the plan and `commit.txt`, and the bucket keeps an old copy of them for one or two days. If this deletion fails, the apply still counts as successful, and the bucket removes the plan later.

### One apply or destroy run at a time for each cluster

Apply and destroy share the concurrency group `cluster-<name>`, and plans use `cluster-<name>.plan`. No group cancels a run that is under way. But by default, GitHub keeps only one waiting run for each group, and a newer one replaces it. So a new apply can push out a waiting destroy. After you start a destroy, stay on its page until it changes from queued to running. GitHub's setting `queue: max` keeps up to 100 runs waiting. The workflows leave it out, because the pinned version of `actionlint` does not know it yet.

**Advanced aspects:**

- **The image of the runner has a fixed name, `ubuntu-24.04`.** `ubuntu-latest` moves to a new version on a day that GitHub chooses, and a tool that worked yesterday can then fail in the middle of a change. `ubuntu-slim` ends each job after 15 minutes, which is too short for an apply.
- **A plan step does not belong in `apply.yml`.** It would make a plan that nobody has read, in a job that already holds the deploy role. Leave planning to `plan.yml`, whose role cannot change a cluster.
- **If a failed apply was to create a cluster,** first read "Recover a partial create" in `README-example.md`, because the plan job stops if Red Hat has the cluster already.

## Four checks between a run and your cluster

These checks stop a person who is not a deployer, a run from another branch, and a plan that nobody has released. You need them because a private repository on GitHub Free has no branch protection, so everyone with write access can change the workflow files (Part 8). A commit cannot change the first and the last check, because they are settings of GitHub and of AWS:

1. **The workflow execution policy** decides who may start a workflow. Only owners and administrators can change it, under *Settings -> Actions -> Policies*, where GitHub offers it. Create one policy for `plan.yml`, `apply.yml` and `destroy.yml` with an **actor rule** that names the deployers (people, teams, apps or roles) and an **event rule** that allows only `workflow_dispatch`. Set it to `active`, because the mode `evaluate` needs Enterprise. GitHub does not say which plan the feature needs, so look whether your repository's settings show it. A personal Free account can have it.
2. **The guard step** comes first in every lifecycle job, right after the checkout, before a tool is installed or AWS is asked. It stops a wrong cluster name, a branch other than `main`, and a person who is not on the list of deployers.
3. **The plan's checksum and its place in S3** (Part 5). Apply takes only the plan whose checksum the person typed. Only the plan role can write to that place, and only `plan.yml` on `main` of this repository gets the plan role. This check holds only while the code on `main` is the reviewed code: the trust policy names the path of `plan.yml`, not its content, and a changed `scripts/apply.sh` could skip the check.
4. **The trust policy in AWS** decides which workflows can take a role. Only administrators of the AWS account can change it. It refuses every run that does not come from the named workflow file on `main`, also when somebody has removed the guard step.

This is what the guard step does; the full script is `scripts/guard.sh`:

```bash
# Schematic: what the guard checks, in this order
# 1. A cluster name, by the strict pattern of scripts/run.sh. GitLab has a guard of its own (the article's Part 2).
[[ "${CLUSTER:-}" =~ ^[a-z][-a-z0-9]{1,18}[a-z0-9]$ ]] || stop "not a cluster name"
[[ "$1" == github ]] || exit 0 # the forge, a literal in the workflow file
# 2. The run is on main.
[[ "$GITHUB_REF" == refs/heads/main ]] || stop "start this run on main"
# 3. The person who started THIS attempt is a deployer. After a re-run,
#    GITHUB_ACTOR still names the first person; GITHUB_TRIGGERING_ACTOR names the second.
person="${GITHUB_TRIGGERING_ACTOR:-}"
[[ -n "$person" ]] || stop "no triggering actor"
[[ " $LIFECYCLE_ACTORS " == *" $person "* ]] || stop "$person is not on the list of deployers"
```

**Every job has the guard,** because "Re-run failed jobs" keeps the results of the jobs that passed. A single guard job at the start would stay green when somebody else re-runs a failed apply. A re-run is possible for up to 30 days, on the same commit and with the rights of the person who started the first run, and AWS accepts it. The guard stops a person who is not on the list. In plan and apply, the commit check of Part 5 also stops an old commit.

**The workflow files give few rights.** Each of them starts with `permissions: {}`, and each job gets only `contents: read` and `id-token: write`. The cluster's name reaches the scripts through `env` and is never pasted into a command.

**Advanced aspects:**

- **GitHub's answer to a start does not say whether a job ran.** GitHub can answer a refused start with HTTP 200 and a refused re-run with HTTP 201. The run then ends as `startup_failure` without a job, or no new attempt appears. So let somebody who is not on the policy's list start `plan.yml`, and look at the run's page, not at the API's answer. There it says `Actor is not allowed to trigger Actions workflows`. Test a re-run too, because GitHub does not document how a policy treats it.
- **In a personal private repository, every collaborator can write.** Only the policy and the list of deployers then keep them from deploying. If somebody should only read, put the repository into an organization, where GitHub lets you give read access alone.
- **The right to start a run is not a review.** The policy and `LIFECYCLE_ACTORS` do not make sure that a second person has read the change. Agree in your team that whoever merges a change does not also release its apply.
- **The list of deployers is weaker than the policy,** because collaborators with write access can change the variable. Where GitHub offers the policy, use both.

## Setting it up, in order

In this order, you find a wrong role, a missing variable or a check that lets too much through before the first cluster costs money.

Before step 1:

- Choose the folder of your first cluster, for example `clusters/demo-public/`. The roles accept only the names in `cluster_names`, and step 3 uses the same name.
- Use the private copy that you have made with [Set up your own copy](../../README.md#set-up-your-own-copy). If you have none yet, make it now.
- Read the two numeric IDs of the owner and the repository, because `trust.tfvars` asks for them: `gh api "repos/<owner>/<repo>" --jq '"\(.owner.id) \(.id)"'`.
- Make sure that the state bucket, the Red Hat service accounts and the billing alarm exist. They come from steps 1, 2 and 4 of [`README-example.md`](../../README-example.md#before-the-first-real-run). If one is missing, do only that step now.

1. **The roles:** apply `terraform/pipeline-trust/`, the *trust root*, with the commands in step 3 of [`README-example.md`](../../README-example.md#before-the-first-real-run). In `trust.tfvars`, use the block `github` in place of `gitlab`. It creates one set of roles (plan, deploy and access) for at most four clusters ([two ways to more](several-accounts.md)). After that, set the [subject's template](#sign-in-to-aws-each-role-accepts-only-its-own-workflow-files).
2. **The repository's variables.** None of them is a secret. Define them in the repository itself, because on GitHub Free a private repository does not get the organization's variables:

   | Variable | Value |
   |---|---|
   | `PLAN_ROLE_ARN`, `DEPLOY_ROLE_ARN`, `ACCESS_ROLE_ARN` | the three roles that step 1 has printed |
   | `AWS_REGION` | the Region of the clusters, the state bucket and the secrets. It must be the same for all three |
   | `STATE_BUCKET` | the name of the state bucket |
   | `RED_HAT_PLAN_SECRET_ID`, `RED_HAT_DEPLOY_SECRET_ID` | the names of the two secrets |
   | `LIFECYCLE_ACTORS` | the deployers' GitHub user names, separated by spaces |
   | `ROLE_SET_NAME` | the `name` in the trust root, if it is not `cluster-lifecycle` |
   | `GITOPS_REPO_SECRET_ID` | only for a private repository: the name of Argo CD's secret (Part 6). If the repository becomes public later, set the variable to `none` and do not delete it: bootstrap then removes the credential from the cluster |
   | `CLUSTER_API_CODEBUILD` or `CLUSTER_API_RUNNER` | only for a private cluster API, the default in `clusters/demo`. Set it in step 5, when the starter exists: the project's name from `terraform/github-runner`, or the label of a single-use runner that you start another way |
   | `MAX_WORKERS`, `ALLOWED_INSTANCE_TYPES` | optional; they can only lower the gate's limits |

   `gh variable list --repo "<owner>/<repo>"` shows what you have set.
3. **Your cluster's files:** fill in the files of your cluster, as steps 6 and 8 of [`README-example.md`](../../README-example.md#choose-your-first-clusters-inputs) describe. Then come back here and add its name to the `options` in `plan.yml`, `apply.yml` and `destroy.yml`. Then commit your changes and push them to `main`, and wait until the workflow `check` is green. The lifecycle workflows start only by hand, so this push creates nothing in AWS.
4. **The workflow execution policy** for `plan.yml`, `apply.yml` and `destroy.yml`, where GitHub offers it. Afterwards, open the policy once more. It must be active, cover all three workflow files, allow only `workflow_dispatch`, and name exactly your deployers.
5. **The starter for private clusters** [and its variable](#set-up-test-and-remove-the-codebuild-starter), only if your cluster has a private API.
6. **Test the refusals.** Start `plan.yml` for each of them:
   - If GitHub offers you the policy, it stops a person who is not on its list.
   - The guard stops a person whom the policy allows, but who is missing in `LIFECYCLE_ACTORS`, also on a re-run. If you are the only deployer, write another name into this variable for the test, and put yours back afterwards.
   - The guard stops a run on another branch. If you remove the guard there, AWS refuses the run.
7. **The first plan:** run `plan.yml` on `main`, and read the plan in the run's log ([what to look for](../operations/plan-and-apply.md#read-the-plan)). The run's summary shows the checksum. No cluster exists yet, so you can stop here.
8. **The last refusal:** run `apply.yml` with this checksum, but with one other character in it. The job must sign in to AWS and then stop with `the state bucket holds no plan with this checksum`.
9. **The first cluster:** run `apply.yml` with the right checksum. Bootstrap and verify follow by themselves. Then practice the removal with this cluster ([`removing-a-cluster.md`](../operations/removing-a-cluster.md)).

Two settings last longer than the setup:

- **Pinned versions:** the workflows name each action by its full commit, with the version as a comment. Keep it so when you update them. Terraform, the AWS CLI and `oc` are pinned with a checksum. You can also add lock files for workflows, as GitHub recommends.
- **The logs:** they disappear after 90 days by default, so [save who has released what](../operations/plan-and-apply.md#save-who-has-released-it).

## Reach a private cluster API from GitHub

A private cluster API answers only inside your network, so bootstrap and verify need a runner there. In this example, a *starter* in AWS makes such a runner when one of these jobs waits, and the runner is gone after this one job. It reaches GitHub over HTTPS (port 443), so your network needs no way in from the internet. Plan, apply and destroy stay on GitHub's own runners.

For a small private cluster with three workers, plan with about 25 minutes from the create to a green verify, and measure it in your own network. About one minute of that is the wait for a runner, because CodeBuild is ready sooner than a new virtual machine.

### Why no runner should stand ready in your network

A runner that waits inside your network is open to everyone who can start a workflow. It takes any job that asks for its label, from any workflow on any branch, and so does a single-use runner while it waits. Only an Enterprise subscription offers [runner groups for named workflows on one branch](https://docs.github.com/en/enterprise-cloud@latest/actions/how-tos/manage-runners/self-hosted-runners/manage-access). Without it, keep these rules:

- **AWS decides which job gets a machine.** The starter checks the person and the workflow's name. A commit cannot change these rules.
- **Each machine runs one job and is gone.** No session and no file is left for the next job. GitHub also warns that a runner which stays can take a new job while it shuts down.
- **The machine itself may do little:** write its log, attach itself to the network and read the account's network settings. Every other right comes from the job's ID token.

These checks stand between a foreign job and your cluster:

```mermaid
%%{init: {
  "theme": "base",
  "themeVariables": {
    "primaryColor": "#1e40af", "primaryTextColor": "#1e293b", "primaryBorderColor": "#1e3a8a",
    "secondaryColor": "#047857", "secondaryTextColor": "#1e293b", "tertiaryColor": "#7c3aed",
    "tertiaryTextColor": "#1e293b", "lineColor": "#475569", "textColor": "#1e293b",
    "mainBkg": "#f8fafc", "nodeBorder": "#64748b", "titleColor": "#1e293b",
    "clusterBkg": "#f1f5f9", "clusterBorder": "#94a3b8",
    "edgeLabelBackground": "#f1f5f9", "fontSize": "12.5px",
    "actorBkg": "#f1f5f9", "actorTextColor": "#1e293b", "actorBorder": "#64748b",
    "actorLineColor": "#94a3b8", "signalColor": "#475569", "signalTextColor": "#1e293b",
    "labelBoxBkgColor": "#f1f5f9", "labelBoxBorderColor": "#94a3b8", "labelTextColor": "#1e293b",
    "loopTextColor": "#1e293b", "noteBkgColor": "#f1f5f9", "noteTextColor": "#1e293b",
    "noteBorderColor": "#94a3b8", "sequenceNumberColor": "#ffffff"
  },
  "flowchart": {"nodeSpacing": 22, "rankSpacing": 34, "wrappingWidth": 300}
}}%%
flowchart TB
    classDef pipe fill:#1e40af,stroke:#1e3a8a,color:#fff,rx:8,ry:8
    classDef forge fill:#475569,stroke:#334155,color:#fff,rx:8,ry:8
    classDef cloud fill:#047857,stroke:#065f46,color:#fff,rx:8,ry:8
    classDef plain fill:#f8fafc,stroke:#64748b,color:#1e293b,rx:8,ry:8
    subgraph STARTER ["1. AWS starter checks the job"]
        direction LR
        JOB["Job asks for<br/>a runner label"]:::forge --> S["Check repository, deployer<br/>and apply workflow"]:::cloud
        S -->|"fail"| NOM["No machine starts;<br/>job waits up to 24 hours"]:::plain
    end
    subgraph WORKER ["2. Job guard checks the run"]
        direction LR
        M["One-job runner"]:::pipe --> G["Check main<br/>and deployer"]:::pipe
        G -->|"fail"| STOP["Job stops"]:::plain
    end
    subgraph TRUST ["3. AWS checks the token against role trust"]
        direction LR
        T["Check both workflow<br/>files on main"]:::cloud -->|"fail"| NOR["No access role"]:::plain
        T -->|"pass"| R["Access role:<br/>bootstrap or verify"]:::cloud
    end
    STARTER -->|"pass: start runner"| WORKER
    STARTER -.->|"a copied label may take an allowed job's runner"| WORKER
    WORKER -->|"pass"| TRUST
```

*A commit can change the guard in the job, but neither the starter nor the trust policy, because both stand in AWS.*

Plan for the risks that remain:

- **A push to `main`:** the starter does not change [what somebody with write access can do](#four-checks-between-a-run-and-your-cluster).
- **A deployer on another branch:** CodeBuild cannot filter waiting jobs by branch, because [`HEAD_REF` works only for pushes and pull requests](https://docs.aws.amazon.com/codebuild/latest/APIReference/API_WebhookFilter.html). So a deployer who starts a workflow named `apply` on another branch gets a machine and its network access. A push to somebody else's branch is enough for that. The job gets no role of the pipeline and cannot sign in to the cluster. Keep the list of deployers short. If only `main` may get a machine, build your own starter (below).
- **A known label:** the label consists of the CodeBuild project's name, the run's ID and the number of the attempt, so everybody knows it as soon as `apply` starts. Another person with write access can queue a job with that label on another branch and may get the machine first. That job gets no role of the pipeline and cannot sign in to the cluster. But it reaches everything that the subnet and the security group allow over HTTPS, including the address of the private API, and it can use the machine's own role. Give the machines a subnet of their own, from which they reach the cluster's API but no other internal service, and a tight security group, and give write access to few people. If your job then waits without a machine, cancel it and run it again.

Enterprise's runner groups close the risks of another branch and of a known label.

### Ways to start the machine

With this choice you decide how much you must look after, and whether a job from another branch can get a machine. The example uses AWS CodeBuild: there is no server, and you pay nothing while no job waits. But CodeBuild cannot refuse a job from another branch. If only `main` may get a machine, build a small starter yourself, which is one more program to maintain. The last row says when each way fits:

| | AWS CodeBuild | A small starter of your own | Actions Runner Controller |
|---|---|---|---|
| What runs | a managed service | a function and an EC2 machine for each job | a controller and pods in a Kubernetes cluster |
| What you look after | the project's settings | the function and its public address, the machine image, the runner's version | the controller and the cluster under it |
| Where the rules are | filters of the webhook: the person and the workflow's name, not the branch | your function, the branch as well | none on GitHub Free: the controller serves every job that names its label |
| Where GitHub's access is kept | in CodeBuild | in a secret that only the function reads | in a secret of that cluster |
| What it costs | about USD 0.005 a minute, nothing while idle | the machine's minutes | that cluster |
| It fits when | you are on AWS and want no server | only `main` may start a machine, your company prescribes the machine image, or shares VPCs between accounts | a platform team already runs it, on a cluster that this pipeline does not build |

**If you build your own starter,** check GitHub's signature first on every request, in the header [`X-Hub-Signature-256`](https://docs.github.com/en/webhooks/using-webhooks/validating-webhook-deliveries). Keep the starter's public address outside the cluster's network. To check the branch, ask GitHub whether the job's `head_sha` belongs to `main`. The field `head_branch` is not enough, because a tag can be called `main` too.

**For a first try,** an administrator can do the starter's work by hand: start two runners with `--ephemeral` inside the network shortly before the apply, set `CLUSTER_API_RUNNER` to their label, and remove them afterwards. GitHub keeps a waiting job for up to 24 hours. While the two runners wait, any other job that names their label can take them.

### Set up, test and remove the CodeBuild starter

Do the setup once, before your first private cluster. Otherwise apply creates a cluster that costs money, and bootstrap cannot reach it.

1. **Choose the network:** a private subnet of its own, with a way out through a NAT gateway. If it is in the cluster's VPC and `machine_cidr` covers the whole VPC, the cluster's private endpoint lets the machine in. Otherwise, or if bootstrap runs into its time limit, add a security group to the endpoint after the create ([`network-prerequisites.md`](network-prerequisites.md)). On port 443, it must admit the machines' own group, which step 4 prints as `machine_security_group`.
2. **Create a fine-grained GitHub token** for this repository only, with an end date. It needs *Administration*, *Webhooks* and *Commit statuses* (read and write) and *Contents* (read). Treat it like an administrator's password, because *Administration* can change the repository's settings and register runners.
3. **Store the token in CodeBuild:**
   - First run `aws codebuild list-source-credentials --region "<region>"`. If it shows a GitHub token, stop. CodeBuild keeps only one for each account and Region, all its projects use it, and an import replaces it. The other projects then work only if your token opens their repositories too.
   - Import the token in the AWS console, or with `aws codebuild import-source-credentials --region "<region>" --cli-input-json "file://$credentials_file"`, where `credentials_file` is the path of the owner-only JSON file with `serverType`, `authType` and `token`. Delete the file at once. Never write the token into the command itself.
   - Let only administrators create CodeBuild projects.
   - Do not keep the token in CodeConnections or Secrets Manager. Both need [rights for the project's service role](https://docs.aws.amazon.com/codebuild/latest/userguide/access-tokens-github.html), and every job on the machine has that role.
4. **Apply `terraform/github-runner`** once, from an administrator's terminal and never from the pipeline.

   **If the account has a CodeBuild starter for another GitHub repository in this Region already,** both use CodeBuild's default GitHub token, of which there is one in each Region. First find out which other projects use it, because a new token replaces it for all of them. Create a token for all these repositories and import it in place of the first. Whoever gets hold of this token reaches all of them, and when it expires, all their starters stop. Give your project a name of its own: replace `cluster-access` in the key and add `-var="name=<project-name>"`. With the same key, Terraform would turn the first repository's starter into yours. Try two starters in a test account first. If two teams should not share a token, run your clusters and their starter in a second AWS account instead.

   ```bash
   # Purpose: the starter: one CodeBuild project, its webhook at GitHub, a security group that lets nothing in,
   # and a service role. Needs an administrator's sign-in to AWS and the access token of step 3 in CodeBuild.
   # Common failure: "Could not find access token" means that step 3 is missing in this account and region.
   # The first time, the plan must only add. If it wants to change something, answer no: this key is in use.
   terraform -chdir=terraform/github-runner init -lockfile=readonly \
     -backend-config="bucket=<state-bucket>" -backend-config="region=<region>" \
     -backend-config="key=admin/github-runner/cluster-access.tfstate" -backend-config="use_lockfile=true" &&
   # The number of each deployer: gh api "users/<name>" --jq .id
     terraform -chdir=terraform/github-runner apply -var="region=<region>" -var="repository=<owner>/<name>" \
     -var='deployer_ids=["<github-user-id>"]' -var="vpc_id=<vpc>" -var='subnet_ids=["<private-subnet>"]'
   ```

   Remove `terraform/github-runner/.terraform` before you run `make check` again. Otherwise the check asks for an AWS sign-in.

   The project belongs to one repository. The filters of its webhook decide which job gets a machine, and all of them must match:

   ```hcl
   # From terraform/github-runner/main.tf: which waiting job may start a machine
   filter_group {
     filter {
       type    = "EVENT"
       pattern = "WORKFLOW_JOB_QUEUED"
     }

     filter {
       type    = "ACTOR_ACCOUNT_ID"
       pattern = "^(${join("|", var.deployer_ids)})$"
     }

     # The name of the calling workflow, apply.yml, not of cluster-access.yml.
     filter {
       type    = "WORKFLOW_NAME"
       pattern = "^apply$"
     }
   }
   ```

   **The service role** may only write the log and attach the machine to these subnets, because every job on the machine has this role. If you write your own, copy the statement `DeleteInterface` as it stands, with the word `IfExists`. Before each build, CodeBuild checks for this right without naming an interface. Without the word, the answer is no, and the build stops with `UNAUTHORIZED_OPERATION_DELETE_NETWORK_INTERFACE`. [AWS's example policy](https://docs.aws.amazon.com/codebuild/latest/userguide/auth-and-access-control-iam-identity-based-access-control.html#customer-managed-policies-example-create-vpc-network-interface) gives the right for the whole account, this one only for the machine's subnets.

   **The state of this root** holds the webhook's address and its secret. Let only administrators read it: with both, somebody could send events of their own to CodeBuild, past the filters. Do not keep the output of a destroy, because it shows the address.

5. **Set the variable `CLUSTER_API_CODEBUILD`** to the project's name, `cluster-access` by default. `cluster-access.yml` then asks for a CodeBuild machine. Without this variable, it uses the label in `CLUSTER_API_RUNNER`. Without both, it runs on one of GitHub's machines, which reach only a public API.
6. **Test the starter before you create a cluster,** first what must work, then what must be refused. Otherwise a filter that never matches looks like a refusal. The real jobs ask for a machine only after a paid apply, so use this workflow, which is also called `apply`, and delete it afterwards:

   ```yaml
   # Purpose: one job on one of the starter's machines, without a cluster and without a sign-in.
   # Save it on main as .github/workflows/try-machine.yml and start it by hand, as a deployer.
   # Common failure: another name than "apply", or the variable of step 5 is not set. The starter then sends no machine.
   name: apply
   on: workflow_dispatch
   permissions: {}
   jobs:
     machine:
       runs-on: ${{ format('codebuild-{0}-{1}-{2}', vars.CLUSTER_API_CODEBUILD, github.run_id, github.run_attempt) }}
       timeout-minutes: 10
       steps:
         - run: curl --silent --output /dev/null --max-time 20 --write-out 'GitHub answers with %{http_code}\n' https://api.github.com/zen
   ```

   First let a deployer start the test workflow on `main`. When CodeBuild shows a machine for this run, the allowed way works. Then test the refusals:

   - Give the workflow another name. No machine comes. Cancel the run, and give the name `apply` back.
   - Let somebody who is not on the list start it. No machine comes. Cancel the run.
   - Let somebody who is not on the list re-run a deployer's run. No machine comes, because AWS looks at the `sender` in GitHub's message.
   - Let a deployer run it on another branch. **A machine does come,** because CodeBuild cannot see the branch. AWS refuses the three roles there, but this small job asks for none. To see the refusal, add `id-token: write` and a step on that branch that asks AWS for each role.

   When all runs have ended, delete `try-machine.yml` from `main` and from this branch.

#### Remove the starter

Do this after the last private cluster is gone, and before you remove the state bucket, which holds the starter's state:

1. Look at the project's build history in CodeBuild and wait until no build is running. Run `init` as in step 4, then `destroy` with the same `-var` values as the apply. Type yes only if the plan removes the starter of your repository and nothing else.
2. If another CodeBuild project in this Region uses the token, leave it at GitHub and in CodeBuild. Otherwise revoke it at GitHub, but only after the destroy, because CodeBuild needs it to delete the webhook.
3. CodeBuild still keeps the revoked token. Take it out with `aws codebuild delete-source-credentials --region "<region>" --arn "<arn>"`; the command `list-source-credentials` from step 3 of the setup shows the ARN.
4. Delete the repository's variable `CLUSTER_API_CODEBUILD`, because it names a project that no longer exists.

#### If no machine starts, and what limits the machines

- **A job without a machine reports no error; it only waits.** Look at the webhook's deliveries at GitHub, where AWS answers "No build triggered" if a filter did not match, and at the project's builds in CodeBuild.
- **A job can ask for a larger machine through its label,** and no filter notices it. `terraform/github-runner` limits what that can cost: four machines at once, 110 minutes for each. So keep `cluster-access.yml`, which holds the label, short and reviewed.
- **Four machines are enough for two clusters at a time,** because each can have one job that ends and one that starts. A fifth job gets no machine and waits until somebody re-runs it. If you run more clusters at once, raise `concurrent_build_limit`.
- **The GitHub token has an end date.** With an expired token, no machine starts, and a new private cluster costs money but stays without its bootstrap. Note the date where the whole team sees it, and import a new token before it.
- **Two of GitHub's own proposals open your network.** Its page on [private networking](https://docs.github.com/en/actions/concepts/runners/private-networking) shows an API gateway and a WireGuard tunnel. Both give the internet a way in, which a private API is meant to prevent, so do not use them here. The third way on that page, a VNet, is for Azure.
- **A fork can bring foreign code onto your machine.** GitHub recommends self-hosted runners only for private repositories, and everyone who can read a private repository can still fork it. So do not run workflows for pull requests from forks.
- **The deploy role stays off these machines.** Somebody else's job can reach them through the label, so nothing there may be able to delete a cluster. Keep plan, apply and destroy on GitHub's own runners.

## The quality gate on GitHub

The gate finds mistakes in a change before the merge. It runs code that nobody has reviewed yet, so its workflow, `.github/workflows/check.yml`, calls `make check` with a token that can only read and without a secret (Part 3):

```yaml
# Schematic: the gate workflow, cut to the lines that carry its safety
on:
  pull_request:            # from a fork, no secret reaches the runner
  push: {branches: [main]}
permissions:
  contents: read           # and no "id-token: write", so no sign-in to AWS can start
jobs:
  check:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with: {persist-credentials: false}   # the token is not kept for later steps
      - run: scripts/no-credentials.sh       # the credential check; again after the tools are installed
      - run: make check
```

- **Pull requests from forks** get no secret from GitHub except the `GITHUB_TOKEN`.
- **On GitHub Free, make "no merge on red" a rule of your team,** because a red check does not stop a merge in a private repository. With Pro, Team or a higher subscription, you can make the check *required* there.
- **The nightly run:** choose a minute that is not the full hour, because GitHub is busiest then. The time is UTC unless you set `timezone`. GitHub can start a scheduled run hours late, or leave it out. If you use `cancel-in-progress`, put the event's name into the concurrency group, so that a merge does not cancel the nightly run.
- **The minutes:** plan about five for each push, and 20 with `scripts/prove-gate.sh`. A nightly run with 20 needs about 620 a month, almost a third of [what GitHub Free includes](#how-many-github-minutes-a-cluster-needs). GitHub rounds every job up to a full minute, so the credential check is a step and not a job of its own. Measure your own runs.

**Advanced aspects:**

- **The trigger decides what foreign code may do.** `pull_request` keeps your secrets from the code of a fork. `pull_request_target` runs with the rights of the base repository, so never use it for this gate.
- **Two settings can undo this protection:** *Send write tokens to workflows from pull requests* and *Send secrets to workflows from pull requests*. With them, code from a fork could change your repository or read its secrets. Leave both switched off.

## How many GitHub minutes a cluster needs

Before you create a cluster, look how many minutes are left this month, because its destroy needs some too. [GitHub Free includes USD 12 a month](https://docs.github.com/en/billing/concepts/product-billing/github-actions), about 2,000 minutes on a standard Linux runner, and you can plan with 50 to 90 of them for the whole life of one cluster. If you allow no spending above that and the minutes are used up, GitHub starts no destroy, and the cluster goes on costing money. With a payment method and a small budget at GitHub, you have a reserve for this case. A destroy [from a terminal](../operations/removing-a-cluster.md#from-a-terminal) needs no minutes at all, so practice it once.
