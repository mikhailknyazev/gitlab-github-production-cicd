#!/usr/bin/env bash
# Purpose: prove that the quality gate can fail. It plants one known defect at a time in a
# throw-away copy of this repository and expects "make check" to stop in the step that owns
# that defect. The clean copy must pass first.
# Common failure: counting "the gate went red" as proof. A copy that cannot find its tools is red
# for every defect. Each case names the step that must stop it, and a planted line that was not
# found is a failure, not a pass.
#
#   scripts/prove-gate.sh      by hand, or on a schedule. It runs the whole gate once per case.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failed=0

# Each copy starts without Terraform's working folders. One shared cache means one download
# of each provider for all copies. The committed lock files still decide what is accepted.
export TF_PLUGIN_CACHE_DIR="$work/providers"
mkdir "$TF_PLUGIN_CACHE_DIR"

# Replace every <from> in <file> by <to>. Stop when <from> is not there: the defect was not planted.
swap() {
  local file="$1" from="$2" to="$3" text
  text="$(<"$file")"
  [[ "$text" == *"$from"* ]] || { echo "nothing to change in $file" >&2; return 1; }
  printf '%s\n' "${text//"$from"/"$to"}" >"$file"
}

# Usage: attempt <name> <first words of the step that must stop it, or "none"> <command that plants it>
attempt() {
  local name="$1" step="$2" copy out last status=0
  shift 2
  copy="$work/copy"
  rm -rf "$copy" && mkdir "$copy"
  # The files only: no Git history, no Terraform working folders, no saved plans.
  (cd "$ROOT" && tar --exclude=.git --exclude=.terraform --exclude=.plans -cf - .) | tar --no-same-owner -xf - -C "$copy"
  if ! (cd "$copy" && "$@"); then
    printf 'WRONG %s: the defect could not be planted\n' "$name"
    failed=1
    return
  fi
  out="$(cd "$copy" && make check 2>&1)" || status=$?
  # The last heading that check.sh printed names the step in which it stopped.
  last="$(grep '^== ' <<<"$out" | tail -n 1 || true)"
  if [[ "$step" == none ]]; then
    if [[ "$status" -eq 0 ]]; then
      printf 'ok    %s: the gate passes\n' "$name"
    else
      printf 'WRONG %s: the gate fails with nothing planted, in "%s"\n' "$name" "$last"
      # The reason stands in the gate's own last lines. A full disk looks like a fault of the files.
      tail -n 15 <<<"$out" | sed 's/^/      /'
      failed=1
    fi
  elif [[ "$status" -ne 0 && "$last" == "== $step"* ]]; then
    printf 'ok    %s: stopped in "%s"\n' "$name" "${last#== }"
  elif [[ "$status" -ne 0 ]]; then
    printf 'WRONG %s: stopped in "%s", expected "%s"\n' "$name" "${last#== }" "$step"
    failed=1
  else
    printf 'WRONG %s: the gate let it through\n' "$name"
    failed=1
  fi
}

unformatted() { printf 'variable "planted" {\ntype=string\n}\n' >>terraform/cluster/variables.tf; }
workers_in_one_subnet() {
  swap terraform/cluster/pools.tf 'coalesce(data.rhcs_hcp_machine_pool.born[each.key].subnet_id, ' \
    'coalesce(var.private_subnet_ids[0], data.rhcs_hcp_machine_pool.born[each.key].subnet_id, '
}
any_subject() { swap terraform/pipeline-trust/trust.tf '"StringEquals"' '"StringLike"'; }
# The three below plant text that holds a dollar sign, so single quotes are meant.
# shellcheck disable=SC2016
unquoted() { printf 'echo $CLUSTER\n' >>scripts/verify.sh; }
# shellcheck disable=SC2016
no_size_limit() { swap scripts/plan-gate.jq 'if $workers > $max_workers' 'if $workers > 1000'; }
# shellcheck disable=SC2016
any_confirmation() { swap scripts/destroy.sh '"${CONFIRM:-}" == "destroy $CLUSTER"' '-n "${CONFIRM:-}"'; }

no_gitlab_job_token() { swap scripts/lib.sh '        export CI_JOB_TOKEN' '        :'; }

# An input that nothing reads: formatted and valid, so only the linter can stop it.
unused_input() {
  printf '\nvariable "planted" {\n  description = "An input that nothing reads."\n  type        = string\n}\n' \
    >>terraform/cost-guard/main.tf
}
broken_yaml() { printf '\nplanted: [\n' >>.gitlab-ci.yml; }
missing_job() { swap .github/workflows/apply.yml '    needs: apply' '    needs: planted'; }
public_state_bucket() { swap terraform/state-bucket/main.tf 'block_public_acls       = true' 'block_public_acls       = false'; }
# The key is put together at run time, so that this file itself holds nothing for the scanner.
leaked_key() { printf 'aws_access_key_id = %s%s\n' AKIA QX4ZR7TB2LMN6WPC >planted-notes.txt; }

attempt "nothing planted" none true
[[ "$failed" -eq 0 ]] || { echo "Stopped: the clean copy does not pass, so no case below would prove anything" >&2; exit 1; }

attempt "Terraform that is not formatted" "Terraform" unformatted
attempt "an input that nothing reads" "Lint" unused_input
attempt "a pipeline file that is not YAML" "Lint" broken_yaml
attempt "a workflow that waits for a job that is not there" "Lint" missing_job
attempt "all worker pools in one subnet" "The cluster's subnets" workers_in_one_subnet
attempt "roles that match subjects by pattern" "The pipeline's roles" any_subject
attempt "a state bucket that allows public ACLs" "Policies" public_state_bucket
attempt "a script with an unquoted variable" "Shell" unquoted
attempt "an access key in a file" "Secrets" leaked_key
attempt "a plan gate with no size limit" "Plan gate" no_size_limit
attempt "a destroy that accepts any confirmation" "Lifecycle scripts" any_confirmation
attempt "a GitLab ref read without the job token" "Lifecycle scripts" no_gitlab_job_token

# The credential guard is its own step in the job, before "make check".
if AWS_ROLE_ARN=planted "$ROOT/scripts/no-credentials.sh" 2>/dev/null; then
  echo "WRONG a credential in the job: the guard let it through"
  failed=1
else
  echo "ok    a credential in the job: the guard stopped"
fi

[[ "$failed" -eq 0 ]] || { echo "Stopped: the gate did not behave as named above" >&2; exit 1; }
echo "The gate stops every planted defect, each in its own step."
