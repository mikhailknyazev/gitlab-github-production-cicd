#!/usr/bin/env bash
# Purpose: every check that needs no credentials, in one command: the quality gate of both forges.
# Common failure: a quality job that holds a cloud role "to be safe". It reads only this repository.
set -euo pipefail
cd "$(dirname "$0")/.."

missing=""
for tool in terraform jq shellcheck tflint checkov gitleaks actionlint git diff find; do
  command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
done
if [[ -n "$missing" ]]; then
  echo "Stopped: not found on PATH:$missing" >&2
  echo "README.md says how to install them. In a new terminal, repeat its export line." >&2
  exit 1
fi
if jq -e . </dev/null >/dev/null 2>&1; then # for jq 1.6, no answer at all is a success
  echo "Stopped: this machine has $(jq --version), and the scripts need jq 1.7 or newer (https://jqlang.org/download/)" >&2
  exit 1
fi

echo "== Terraform: format, locked providers, validate"
terraform fmt -check -recursive -diff terraform clusters ||
  { echo 'Stopped: a file is not formatted. "terraform fmt -recursive ." repairs it.' >&2; exit 1; }
echo "The first run downloads about 4 GB of providers, which takes a few minutes."
for root in cluster pipeline-trust state-bucket cost-guard github-runner; do
  terraform -chdir="terraform/$root" init -backend=false -input=false -lockfile=readonly >/dev/null
  terraform -chdir="terraform/$root" validate
done

# Terraform itself only warns about an unknown name in a -var-file, and only in a real plan.
for file in clusters/*/cluster.tfvars; do
  while IFS= read -r name; do
    grep -q "^variable \"$name\" {" terraform/cluster/variables.tf ||
      { echo "Stopped: $file sets $name, which terraform/cluster/variables.tf does not declare" >&2; exit 1; }
  done < <(sed -nE 's/^([A-Za-z_][A-Za-z0-9_-]*)[[:space:]]*=.*/\1/p' "$file")
done

echo "== Lint: TFLint, YAML and workflow files"
for root in cluster pipeline-trust state-bucket cost-guard github-runner; do
  tflint --chdir="terraform/$root" --config="$PWD/.tflint.hcl"
done
# Every YAML file must parse. Checkov's own Python brings the parser. This proves the syntax only,
# not that GitLab or Kubernetes knows the keys.
yaml_python="$(dirname "$(readlink -f "$(command -v checkov)")")/python3"
find . -name .terraform -prune -o \( -name '*.yml' -o -name '*.yaml' \) -type f -print0 |
  xargs -0 "$yaml_python" -c '
import sys, yaml
bad = 0
for name in sys.argv[1:]:
    try:
        with open(name) as stream:
            list(yaml.compose_all(stream))
    except yaml.YAMLError as error:
        print(f"Stopped: {name} is not valid YAML: {error}", file=sys.stderr)
        bad = 1
sys.exit(bad)'
# GitHub's workflows: unknown keys and contexts, missing jobs, and ShellCheck on each "run" step.
actionlint .github/workflows/*.yml

echo "== The cluster's subnets: ingress and worker placement"
terraform -chdir=terraform/cluster test

echo "== The pipeline's roles: who may take them, and what they are limited to"
if ! terraform -chdir=terraform/pipeline-trust test; then
  # Terraform 1.15.4 can crash while it prints why one of these tests failed.
  echo 'Stopped: a role test failed. The last line "run ... fail" names it, also when Terraform reports a crash after it.' \
    "The tests are in terraform/pipeline-trust/tests/trust.tftest.hcl" >&2
  exit 1
fi

# In the same step, the starter of GitHub's machines: who gets one, and what its role may do.
terraform -chdir=terraform/github-runner test

echo "== Policies: Checkov"
# --skip-download keeps the scan offline. An accepted finding is a checkov:skip line, with its
# reason, inside the resource it is about; any other finding stops the gate.
checkov --directory terraform --framework terraform --skip-download --quiet --compact

echo "== Shell: ShellCheck"
shellcheck -x -P . scripts/*.sh tests/*/run.sh tests/*/stubs/*

echo "== Secrets: Gitleaks"
# --verbose names the file and the line of each finding. --redact keeps the value itself out of the log.
gitleaks dir . --config .gitleaks.toml --redact --verbose --no-banner

echo "== Plan gate: test plans"
# Not "run.sh && echo": a failure on the left of "&&" does not stop a script under "set -e".
if ! plan_gate_report="$(tests/plan-gate/run.sh)"; then
  printf '%s\n' "$plan_gate_report" >&2
  echo "Stopped: a plan-gate case did not behave as its file name says" >&2
  exit 1
fi
echo "all plan-gate cases behave as named"

echo "== Lifecycle scripts: refusal paths against stand-in tools"
tests/lifecycle/run.sh

echo "== Removing a setup: two setups in one AWS account, of stand-ins"
tests/remove-setup/run.sh

echo "All offline checks passed."
