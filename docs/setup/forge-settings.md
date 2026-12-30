# GitLab settings outside the YAML files

The pipeline files cannot protect themselves: whoever may change the project's settings can also change who starts a job, and on which runner. So make the settings on this page before you switch CI/CD on. They keep code that nobody has reviewed away from the runners with cloud rights.

**Keep the project's CI/CD variables empty,** because a project variable could change the deploy job. Names that are not secret stand in the protected pipeline file: the Region, the state bucket, the roles, the Red Hat secrets, and, for a private project, `GITOPS_REPO_SECRET_ID` beside the bootstrap job (the article's Part 6). `scripts/gitlab-guard.sh` stops every lifecycle job that gets a variable which it does not expect. It lets names pass that begin with `CI_`, `GITLAB_` or `FF_`.

## The project

These settings decide who can change, start and read the pipeline, and no line in the pipeline file can make up for a wrong one:

- **Protect only the default branch.** Set *Allowed to push and merge* to *No one*, so that every change goes through a merge request. *Allowed to merge* is your list of deployers. Community Edition knows only roles there, so every Maintainer can deploy, and can also change these settings. Give this role to few people; to name single people or groups, you need Premium.
- **Give merge-request pipelines nothing that is protected.** Clear *Allow merge request pipelines to access protected variables and runners*, which is on in every new project. Since GitLab 18.1, it lets a merge-request pipeline between two protected branches of the project use protected variables and runners, if a person with the right starts it. Merge requests from forks never get them.
- **Set the subject of the ID tokens and switch off forks,** both through the Projects API (Part 4). The subject is the line in a job's token that names the project and the branch. Read both back with `GET`.
- **Let nobody type pipeline variables.** GitLab can accept them in the form for a new pipeline and also when a person starts a manual job. Set *Minimum role to use pipeline variables* to *No one allowed* (`ci_pipeline_variables_minimum_override_role: no_one_allowed`) and look at it in each project. Every check of the pipeline relies on it: with a typed variable, somebody could replace one of GitLab's own, and the guard cannot tell the two apart. People still type the cluster, the checksum and the confirmation for destroy, because these are inputs, not variables.
  - Test it once for a manual job as well: start apply with an extra variable, and GitLab must refuse it. On a retry with an extra variable, GitLab 19.6.3 can answer only `Internal server error`. What counts is that no new job exists.
  - Read this setting in projects that exist already, too. A project on 19.6 can still allow Developers, although GitLab's pages name Maintainer as the default.
  - The setting *Allow pipeline variables by default* of the whole server decides only what new projects in new groups begin with: Developer while it is on, *No one allowed* while it is off. On GitLab.com, new projects in new namespaces begin with *No one allowed*.
- **Decide who may read the logs.** They contain Terraform's plans. In a private project, every member from Guest up can read them; in a public one, everybody. Keep the project private, and clear *Project-based pipeline visibility* if Guests should not see the plans.

## The runners

A runner sees the tokens with which its jobs sign in to AWS, so unreviewed code must never run on the machines that deploy.

**Protected runners for this project alone:** `lifecycle` and `cluster-access`. Lock both to the project, switch off *Run untagged jobs*, and give each one tag. A new runner is neither protected nor locked, and one that was created through the API takes jobs without a tag. Then jobs from an unreviewed branch could run on the machines that deploy.

| Tag | Jobs | Time limit, at least |
|---|---|---|
| `lifecycle` | plan, apply, destroy | 170 minutes |
| `cluster-access` | bootstrap, verify | 100 minutes |

A runner's time limit must not be shorter than that of its longest job. With separate runners, the one that reaches the cluster never holds the deploy role.

- **A new virtual machine for each protected job,** so that the next job finds nothing of the last one. A new container is not enough: unless `cache_dir` is set, the Docker executor keeps its cache in volumes that stay between jobs. `clear-docker-cache` removes them, but the machine is still shared.
- **No other runner for these jobs.** Switch off group runners and instance (shared) runners for this project; both are on in a new one. *Protected* limits what a runner takes, not where a job goes. So any other runner with the tag `lifecycle` could take an apply job, together with its ID token, and AWS would not notice. If you use a shared runner for the quality gate, make sure that no shared runner has the tag `lifecycle` or `cluster-access`.
- **Another runner for the quality gate,** not protected and with *Run untagged jobs* switched on. The job `check` has no tag, so a protected runner whose *Run untagged jobs* is off never takes it. Without this runner, it waits and fails after an hour or two. Give its machine at least 10 GB of free disk for each job at a time, because the gate downloads about 4 GB of Terraform providers. If the disk fills up, the job ends, but GitLab can go on showing it as running for many minutes.
- **The network:** for a private cluster, `cluster-access` stands inside the cluster's network (Part 6). From each runner's machine and from its first job, try Git, the API and the container registry, each with a sign-in. A 403 from your proxy or from NGINX means that an allowlist lacks the address ([running GitLab yourself](running-gitlab-ce.md)).

## Keep the jobs that review apart from those that deploy

Code that nobody has reviewed must never run with the rights of apply. Two points are easy to miss:

- **The rule for merge requests (`merge_request_event`) stays in `.gitlab-ci.yml` itself.** By GitLab's documentation, rules in an included file do not switch on merge-request pipelines. So if you move the rule there, your merge requests could stay unchecked.
- **An environment does not protect a variable.** A job only has to name the environment, and nothing in Community Edition limits which job may do that. So keep all variables out of the project; the protected pipeline file and the protected runners do the separating.

## Push the first commit with CI/CD off

The first push can start a pipeline before the runners are ready. So [push with CI/CD switched off](first-setup.md#7-push-once-then-close-main). The push option `ci.no_pipeline` does not help, because GitLab 19.6.3 follows it only behind a feature flag.

## When the quality gate is red, or a job waits, for no visible reason

- **A harmless name can turn the quality gate red.** Gitleaks can take the value of `GITOPS_REPO_SECRET_ID=` for a credential if it contains digits. Choose a name without digits, or allow this one line in `.gitleaks.toml`.
- **The resource group puts single jobs in a queue, not whole pipelines.** Between two jobs, another pipeline for the same cluster can step in; apply then refuses its plan if the state has changed, and you make a new one. A parent pipeline with `strategy: mirror` on its trigger job can hold the group for a whole run; without a strategy, that job ends at once and frees it. But a forgotten pipeline then blocks all others until it is cancelled, and you would have to change the example's rules and guard, which refuse child pipelines.

## See what a job's token says

AWS refuses a subject with one wrong character, and does not tell you which one it is. To see yours, add these jobs to `ci/lifecycle.gitlab-ci.yml` for a while and merge. Start a pipeline as for a plan, with a cluster named, and read the issuer and the subject that they print. Then remove the jobs:

```yaml
# Purpose: print the issuer and the subject of an ID token, to compare them with gitlab.host and gitlab.subject in trust.tfvars.
# Common failure: printing the whole token into the log. This one opens nothing, because no role in AWS
# trusts its audience; one with a role's audience would open that role until it ends.
subject-of-plan:
  extends: .lifecycle
  stage: plan
  id_tokens:
    GITLAB_OIDC_TOKEN:
      aud: urn:nobody
  script:
    - >-
      jq -rn 'env.GITLAB_OIDC_TOKEN | split(".")[1] | gsub("-"; "+") | gsub("_"; "/")
      | . + ("==="[:(4 - length % 4) % 4]) | @base64d | fromjson | .iss, .sub'

subject-of-apply:
  extends: subject-of-plan
  environment:
    name: cluster-lifecycle
    deployment_tier: production
    action: prepare
```

The subject of the first job must equal `gitlab.subject`, and that of the second `gitlab.subject` with `:deployment_tier:production` at its end. Try the jobs in a test project first.

## Read these fields back

GitLab says nothing about a field that it does not know, so read the project back with `GET /api/v4/projects/<project-id>`. The last command in step 4 of [`first-setup.md`](first-setup.md) does this and names each field below that has another value. Once CI/CD is on, it also names `builds_access_level`, which is right then. Use a Maintainer's rights; a lower role does not see the fields that begin with `ci_`:

| Field | Value | What it does |
|---|---|---|
| `only_allow_merge_if_pipeline_succeeds` | `true` | *Pipelines must succeed*: blocks merges while the pipeline is not green |
| `allow_merge_on_skipped_pipeline` | `false` or empty | A skipped pipeline does not count as green |
| `ci_pipeline_variables_minimum_override_role` | `no_one_allowed` | Refuses variables that somebody types when starting a pipeline or a manual job |
| `protect_merge_request_pipelines` | `false` | Merge-request pipelines get no protected variables or runners (a new project has `true`) |
| `shared_runners_enabled`, `group_runners_enabled` | `false` | Only the project's own runners take its jobs (a new project has `true`) |
| `visibility` | `private` | Only members see the project. Every Developer among them can read the log of a plan. The saved plan itself stays in the state bucket |
| `ci_config_path` | empty | GitLab reads `.gitlab-ci.yml` from this project, so a change needs a merge request. With [another project or address](https://docs.gitlab.com/ci/pipelines/settings/#specify-a-custom-cicd-configuration-file) there, foreign code would run on your protected branch with its AWS roles |
| `ci_id_token_sub_claim_components` | `["project_path","ref_type","ref","ref_protected","deployment_tier"]` | AWS sees the branch, whether it is protected, and the tier `production` |
| `forking_access_level` | `disabled` | No new forks |
| `ci_allow_fork_pipelines_to_run_in_parent_project` | `false` | Code from a fork that exists already does not run on the project's runners. A new project has `true`: once a Maintainer starts such a pipeline, it runs on the ordinary runner and reads variables that are not protected. Also cancel fork pipelines that are open |

### Read the protection of the branch and the runners

Two more reads show what the project's own settings do not name:

- `GET /api/v4/projects/<project-id>/protected_branches` shows only the default branch. Its `push_access_levels` hold only `access_level: 0` (*No one*), and its `merge_access_levels` your deployers.
- `GET /api/v4/runners/<runner-id>` shows `access_level: ref_protected`, `locked: true` and `run_untagged: false` for each protected runner.
