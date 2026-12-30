# The scripts of this example

The scripts do the work of the pipeline. GitLab, GitHub and a person at a terminal call the same ones, so you can try a step by hand
and know that the pipeline does the same.

Run them from the root of the repository, in Bash. If you call a script yourself, its command stands here.

## The five steps of a cluster

By hand, run `make cluster.<name>.<step>`, for example `make cluster.demo.plan`. First sign in to AWS, and export what
[Choose your first cluster's inputs](../README-example.md#choose-your-first-clusters-inputs) names at its end, under "From a terminal".
Bootstrap and verify must also reach the cluster's API. If the cluster's file sets `sign_in`, only the pipeline can run these two.

| Script | What it does | What it changes |
|---|---|---|
| `plan.sh` | Makes a plan, sends it through the plan gate, and saves it in the state bucket under its checksum. The two limits for workers stand at its top | Only the saved plan. While it works, it holds the lock on Terraform's state |
| `apply.sh` | Fetches the plan whose checksum you name in `PLAN_SHA256`, and applies exactly this one | The cluster, its AWS roles and its secret. It also deletes the used plan |
| `bootstrap.sh` | Installs OpenShift GitOps, gives Argo CD its access to Git, and waits until the cluster matches Git | The cluster's content |
| `verify.sh` | Compares what Terraform's state, the cluster and Argo CD say with what you asked for: version, workers, Operators and content | Nothing |
| `destroy.sh` | Removes the cluster after a typed confirmation in `CONFIRM`, and then asks AWS what is left | Removes the cluster, its AWS roles and its secret |

These files stand behind them. You do not call them yourself, apart from `left-behind.sh`:

| File | What it is for |
|---|---|
| `run.sh` | Turns `demo.plan` into a call of `plan.sh` for the cluster `demo`. The pipelines and the `Makefile` call it |
| `lib.sh` | What the five steps share: checked inputs, the sign-in to Red Hat and to the cluster, and the start of Terraform |
| `plan-gate.jq` | The plan gate: it refuses a dangerous plan before a person reads it. `plan.sh` calls it |
| `first-admin.sh` | Fetches a first sign-in that ends after some hours, for a cluster with `sign_in` in its file. `apply.sh` calls it |
| `github-cluster-token.sh` | Gives `oc` a new token for each call, for such a cluster on GitHub |
| `left-behind.sh` | Asks AWS what is left of a cluster, and changes nothing. `destroy.sh` calls it at its end. You can call it at any time, with only your own sign-in to AWS: `scripts/left-behind.sh <cluster-name> <region> [<cluster-id>]`. With the ID, it also finds what Red Hat has created |

## The first lines of each job

| File | What it is for |
|---|---|
| `gitlab-guard.sh` | On GitLab: checks the cluster's name, the project, the branch, and that no unknown variable has come in, before the job signs in |
| `gitlab-sign-in.sh` | On GitLab: exchanges the job's token for a short AWS session |
| `gitlab-credential.sh` | On GitLab: gives Git the job's token only for this project, when a script asks for the newest commit |
| `guard.sh` | On GitHub: checks the cluster's name, the branch, and whether the person who started this attempt may do so, also when a run is repeated |
| `no-credentials.sh` | In the quality gate, on both: stops if the job can see a sign-in to AWS, Red Hat or a cluster |

## The checks and the tools

| Script | What it is for | How you call it |
|---|---|---|
| `check.sh` | [The quality gate](../docs/reference/quality-gate.md), all checks in their order | `make check` |
| `prove-gate.sh` | Puts one known defect at a time into a copy, and expects the gate to find it. A nightly run of the pipeline calls it too | `scripts/prove-gate.sh` |
| `install-tools.sh` | Installs Terraform, the AWS CLI and `oc` in exact versions into a new folder, which you then put first on your `PATH`. For Linux | `scripts/install-tools.sh <new-folder>` |
| `install-scanners.sh` | The same for TFLint, Checkov, Gitleaks and actionlint. Here, the folder's `bin` goes on your `PATH` | `scripts/install-scanners.sh <new-folder>` |

## The end

When no cluster is left, `scripts/remove-setup.sh <part>` removes what the first setup has created on GitLab and in AWS, one part with each call. Follow
[Remove the setup again](../docs/setup/first-setup.md#remove-the-setup-again), because the order of the parts matters.

If you change a script, run [its tests](../tests/README.md#run-them).
