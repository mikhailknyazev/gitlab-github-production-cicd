# GitLab or GitHub for Production CI/CD with AWS and OpenShift

With this repository, a team uses GitLab or GitHub to create, change and remove clusters of Red Hat OpenShift Service
on AWS with hosted control planes (ROSA HCP), and no longer depends on one person's laptop:

- **GitLab and GitHub run the same scripts.** The scripts also run from a terminal.
- **Each job signs in for itself,** for a few hours at most. No cloud key is stored in the forge (GitLab or GitHub).
- **Test and production use the same steps and scripts,** so each run in test is practice for production.
- **You can begin without a paid subscription,** on self-managed GitLab Community Edition or on GitHub Free. For
  another edition or another forge, see [what changes](docs/design/other-forges.md).
- **A person reads Terraform's plan before a cluster is created or changed,** and the pipeline applies exactly this
  plan. Each removal ends with a check for leftovers.

This is the working example for the article [*Using GitLab or GitHub for Production CI/CD with AWS and OpenShift*](https://www.linkedin.com/pulse/using-gitlab-github-production-cicd-aws-openshift-knyazev-phd-sndkc), under the
[MIT license](LICENSE). The article explains the design and the reasons behind it. Here you find the
complete pipelines, Terraform configuration, scripts and tests, and [guides](docs/README.md) on single topics.

## Where to start

You need not read everything. Take the line that matches what you want to do now:

- **To review the design in five minutes:** open [Architecture](docs/design/architecture.md) first. It shows the jobs, AWS roles
  and secrets on one page. [Decisions](docs/design/decisions.md) then gives the trade-offs and alternatives.
- **To find the files for a need,** such as an audit or more clusters:
  [`docs/design/use-cases.md`](docs/design/use-cases.md). For a private cluster, give your network team
  [this checklist](docs/setup/network-prerequisites.md#also-for-a-private-api).
- **To build pipelines of your own:** [`docs/setup/your-own-pipelines.md`](docs/setup/your-own-pipelines.md) gives the steps in order,
  and the decisions before the first production cluster. If a pipeline already manages your cluster, begin with
  [the steps for that case](docs/setup/your-own-pipelines.md#if-a-pipeline-already-manages-your-cluster).
- **To try something without a cloud account:** [run the offline checks](#run-the-offline-checks). The checks need no
  account and no credentials. You need Bash, and an internet connection to install the tools.
- **To set up the pipeline:** look at [the cost](#questions-that-come-up-first) first, and then follow
  [Set up your own copy](#set-up-your-own-copy). It leads you through the guide for GitLab or for GitHub.
- **When something is wrong:** [a job ends red](docs/operations/plan-and-apply.md#when-another-job-ends-red),
  [a cluster or its state is lost](docs/operations/day2-and-production.md#backup-and-rebuild),
  [the destroy job ends red](docs/operations/removing-a-cluster.md#when-the-destroy-job-ends-red), or
  [GitLab or GitHub is down and a cluster must go](docs/operations/removing-a-cluster.md#from-a-terminal).
- **To see what it does on real clusters:** [What this example has demonstrated](docs/design/demonstrated.md) gives the results and
  how long each step takes. It also names [what to try first](docs/design/demonstrated.md#try-these-first-in-your-own-environment)
  in your own environment.

## Run the offline checks

The commands in this repository are for Bash. On a Mac, type `bash` in each new terminal first, because its own
shell, zsh, reads some of these commands differently.

The checks show whether the tools work on your machine and the code passes its tests, before
anything costs money. They need no cloud account and no credentials, and they change nothing in any cloud.
The first run takes five to ten minutes and about 5 GB of disk space, because it downloads the tools and
Terraform's providers.

**On Linux,** first install what the checks expect from the machine itself. These are the packages on Debian 13 and on
Ubuntu 24.04 and newer. Older releases and RHEL 9 bring jq 1.6, but the checks need 1.7, so take that one from
[jq's download page](https://jqlang.org/download/). Python must be 3.10 or newer.

```bash
# Purpose: install what the installers and the checks expect from the machine itself.
# Common failure: python3 without python3-venv. The second installer then stops.
sudo apt-get update && sudo apt-get install ca-certificates curl tar unzip git jq make diffutils findutils \
  shellcheck python3 python3-venv
```

Then clone this repository, open Bash in its folder, and run:

```bash
# Purpose: install the pinned tools outside the repository, then run the offline checks.
# Common failure: tools from the machine's own packages. Their versions are not the pinned ones.
scripts/install-tools.sh "$HOME/cluster-tools" &&
  scripts/install-scanners.sh "$HOME/cluster-scanners" &&
  export PATH="$HOME/cluster-tools:$HOME/cluster-scanners/bin:$PATH" &&
  make check
```

Repeat the `export` line in each new terminal.

**On a Mac** (Apple silicon required), the two installers do not work, because they are made for Linux. Install the tools in the
versions that [`README-example.md`](README-example.md) lists under "Run the offline checks", plus `jq` 1.7 or newer and ShellCheck, and put them on your
`PATH` in each new terminal. For Checkov, that is the `bin/` folder of its virtual environment, because the check also reads YAML files
with the Python there. Then run `make check`.

`make check` is also the *quality gate*, which the pipeline runs for each merge or pull request. To
see that it catches mistakes, run `scripts/prove-gate.sh`: it puts in one known defect at a time, and takes 15 to 30 minutes. The gate
does not know the schemas of GitLab CI and Kubernetes, so check your own changes to those files separately.

## Set up your own copy

Follow this order, and your cluster settings and run logs stay private. On GitLab, no pipeline starts before you
switch CI/CD on. On GitHub, the first push starts only the workflow `check`, which needs no cloud account.

1. Copy the repository into a private repository or project of your own. Do not use GitHub's *Fork*
   button: a fork of a public repository stays public, with your cluster settings and run logs.
   - **On GitLab,** follow [`docs/setup/first-setup.md`](docs/setup/first-setup.md) from its first line. It makes the
     copy and creates the project, with CI/CD switched off until the settings and the runners are ready.
   - **On GitHub,** create an empty private repository, clone this one, and run
     `git remote set-url origin "<address of your repository>" && git push -u origin main`. The push starts
     the `check` workflow, which then also runs every night. Remove its `schedule` block if you do not
     want to spend those runner minutes.
   - **On both,** keep `CHANGELOG.md`, because the topmost version in it is the one that you have copied.
     [`docs/operations/day2-and-production.md`](docs/operations/day2-and-production.md#a-newer-version-of-this-example) explains how to take over a newer one.
2. Keep the files in their original paths. GitHub reads workflows only from `.github/workflows/`
   at the repository root, and GitLab reads `.gitlab-ci.yml` at the root (which includes
   `ci/lifecycle.gitlab-ci.yml`). Keep both forges' files and `clusters/demo/` because the tests
   reference them. Each forge ignores the other's files. `clusters/demo-public/` has a public API and is the easier
   first cluster. Delete it only if you will not use it.
3. Set it up once. On GitLab, go on in the guide from step 1; it has a command for each step, up to
   the first saved plan. On GitHub, begin with
   [Before the first real run](README-example.md#before-the-first-real-run). It says when to go on to
   [`docs/setup/github-form.md`](docs/setup/github-form.md#setting-it-up-in-order) and when to come back. Before you create anything, look at how to
   [remove everything again](README-example.md#remove-everything-again).
4. Run the whole workflow once with a test cluster in your own AWS account before you rely on it.

### The first check in your copy

The job `check` needs no account at AWS or Red Hat, so it is a good first run:

- **On GitHub,** your push in step 1 has started it. Open *Actions* and then `check`. For the check alone, you can stop
  when it is green. If there is no run, Actions is switched off for the
  repository or the organization. If the run fails before its first command, read its message: the
  list of allowed actions may lack `actions/checkout`.
- **On GitLab,** follow [first setup](docs/setup/first-setup.md) through
  [step 9](docs/setup/first-setup.md#9-make-the-first-change), and stop when the merge request has passed. For the
  check alone, some steps are shorter:
  - Step 1: leave out the installers, because the job brings its own tools.
  - Step 2: sign in only to GitLab.
  - Step 3: skip it.
  - Step 6: fill in only the project's address and the image.
  - Step 8: take out the lines that begin with `lifecycle` and `cluster-access`, so that only the runner for `check`
    is registered. If the job stays pending, look whether that runner accepts jobs without a tag.
- **On both,** the job stops if it finds a cloud key, and names the variable, such as
  `AWS_ACCESS_KEY_ID`. Somebody has set it for the whole project, group, organization or runner. Limit it
  to the jobs that need it, and start the check again.

## What is where

Each of the first four folders has a page of its own that explains its files:

| Path | What it holds |
|---|---|
| [`docs/`](docs/README.md) | The guides, in four folders: design, setup, operations and reference |
| [`scripts/`](scripts/README.md) | The program behind each step of the pipeline, the checks and the installers |
| [`terraform/`](terraform/README.md) | The cluster and its worker pools, the pipeline's AWS roles, the state bucket, the billing alarm and a runner for GitHub |
| [`tests/`](tests/README.md) | The tests of the scripts and of the plan gate, which need no cloud |
| [`README-example.md`](README-example.md) | The command for each step, from the first bucket to the removal of everything |
| `clusters/` | One folder for each cluster, with its inputs and the content that Argo CD installs: `demo` has a private API, `demo-public` a public one |
| `.gitlab-ci.yml`, `ci/` | The quality gate and the lifecycle pipeline on GitLab |
| `.github/workflows/` | The same on GitHub |
| `bootstrap/` | The manifest that installs OpenShift GitOps, Red Hat's Argo CD, in a new cluster |
| `tekton/` | The quality gate as a Tekton run, for teams that already use OpenShift Pipelines |
| `Makefile` | The short commands, such as `make check` |
| `.tflint.hcl`, `.gitleaks.toml` | The settings of two checks: TFLint and Gitleaks |
| `CHANGELOG.md` | What each version of this example changes |

## Questions that come up first

- **What does it cost?** Up to the first plan, there is no cluster, and you pay about USD 1 a month, plus the machines for
  GitLab and the runners. With the network for a cluster, each NAT gateway adds about five US cents an hour. If you run GitLab yourself on AWS, budget about USD 260 a month for its server with one runner
  ([details](docs/setup/running-gitlab-ce.md)). A cluster with three workers costs about USD 36 a day in Northern Virginia, before traffic and load
  balancers. Some things can [stay behind](docs/operations/removing-a-cluster.md#what-can-be-left-behind) after it, and a few
  of them go on costing money.
- **How long does it take to try it?** The checks alone take five to ten minutes and need no account. For a test cluster, plan 35 to 65
  minutes of waiting: 15 to 30 for the create, about 5 for its content and checks, and 15 to 30 for the removal. If it runs for
  two hours with three workers, it costs about USD 3. The setup before the first cluster depends on how fast your organization gives you the accounts and rights.
- **Which files do I change for my first cluster?** Those in `clusters/demo-public/`. Its API is public, so you need no
  runner inside the cluster's network. Then add the cluster's name to the
  pipeline's list, and let an administrator add it to the AWS roles
  ([the steps](docs/design/use-cases.md#a-platform-team-gives-clusters-to-many-product-teams)).
- **Can I use a network that we have already?** Yes, the example expects a VPC and subnets of your own. They must meet
  [this checklist](docs/setup/network-prerequisites.md#for-every-cluster), and there are extra steps for
  [a proxy](docs/setup/network-prerequisites.md#if-the-way-out-goes-through-a-proxy).
- **Can I use another AWS Region?** Yes, each Region that offers ROSA HCP. Create the state bucket and the secrets there,
  and set the Region in the pipeline ([the list](docs/setup/several-accounts.md#3-prepare-the-account)).

## License

You may use, change and pass on this example, also in your company, as long as you keep its license
text. It is the MIT license, in [`LICENSE`](LICENSE). This is an independent example, not a product of Red Hat, AWS,
GitLab or GitHub. It comes "as is", without warranty of any kind, and you use it at your own risk.
