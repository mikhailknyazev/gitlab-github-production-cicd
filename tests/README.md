# The tests of this example

These tests show before the merge which plans the gate lets through, where the scripts stop, and that the removal of one
setup leaves another one whole. They need no cloud account and no credentials.

## Run them

Install the tools with the commands on [the front page](../README.md#run-the-offline-checks). `make check` then runs all tests.
If you have changed only one part, run its suite alone, from the root of the repository:

```bash
# Purpose: one suite alone, for the plan gate, the lifecycle scripts, or the removal of a setup.
# Common failure: a new terminal without the export line of the installers. A tool is then missing.
tests/plan-gate/run.sh
tests/lifecycle/run.sh
tests/remove-setup/run.sh
```

[The quality gate, step by step](../docs/reference/quality-gate.md#what-each-step-checks) explains what the tests refuse, and why.

## The files in this folder

| File | What it is for |
|---|---|
| `plan-gate/run.sh` | Sends each sample plan through the plan gate, `scripts/plan-gate.jq`. It also tries inputs of a wrong type and unknown forms of a plan |
| `plan-gate/pass-*.json` | Ten plans that the gate must let through, for example a create, other tags, the steps of an upgrade, and a plan without changes |
| `plan-gate/refuse-*.json` | Fourteen plans that the gate must refuse, for example a replaced cluster, too many workers, or a sign-in value among the inputs |
| `lifecycle/run.sh` | Runs plan, apply, bootstrap, verify and destroy, the sign-in on GitLab, and the check for leftovers. It looks at the exit code, the message, and the calls that a script makes or must not make |
| `lifecycle/stubs/` | Stand-ins for `aws`, `curl`, `git`, `oc` and `terraform`, small programs that answer like the real ones |
| `remove-setup/run.sh` | Removes one of two setups in a made-up AWS account, and checks that the other one stays whole |
| `remove-setup/stubs/` | Stand-ins for `aws`, `curl` and `terraform` that keep a small AWS account in temporary files |

## The tests that stand elsewhere

Terraform's own tests stand beside the code that they test, and use stand-ins for AWS and Red Hat:

| File | What it tests |
|---|---|
| `terraform/cluster/tests/network.tftest.hcl` | The subnets, the worker pools, and the inputs and outputs of a cluster |
| `terraform/pipeline-trust/tests/trust.tftest.hcl` | Who may take each of the pipeline's roles, and what the role may do |
| `terraform/github-runner/tests/runner.tftest.hcl` | Which job on GitHub may start a machine, how large the machine is, how long it lives, and what it may do |

To run one of them alone, name its folder in both commands:

```bash
# Purpose: the tests of one Terraform folder, here the cluster's.
# Common failure: leaving out the first command. Terraform then does not find its providers.
terraform -chdir=terraform/cluster init -backend=false -input=false -lockfile=readonly &&
  terraform -chdir=terraform/cluster test
```

`scripts/prove-gate.sh` tests the quality gate itself. It copies the repository, puts in one known defect at a time, and
expects the right check to stop. Run it when you change the gate. A nightly run of the pipeline calls it too.

## Add a test

- **For the plan gate:** copy the sample plan that is nearest to your case, change one thing in it, and name it
  `pass-<case>.json` or `refuse-<case>.json`. `run.sh` finds it by its name.
- **For a script:** add a case to the `run.sh` of its suite. Say what the stand-in answers, and check the exit code and the calls.
- **For Terraform:** add a `run` block with an assertion to the test file of the folder.
- **For a check of your own in the quality gate:** add a defect to `scripts/prove-gate.sh` that this check must find.
