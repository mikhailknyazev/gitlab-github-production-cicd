#!/usr/bin/env bash
# Purpose: prove the decisions of all five targets, the guard, the absence check and the GitLab
# sign-in with stand-ins for terraform, aws, oc and curl.
# No cloud, no credentials: each case checks an exit status and what the script did or refused to do.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

native_git="$(type -P git)" || exit 1
cp -R tests/lifecycle/stubs "$work/stubs"
# Nothing sleeps in a test, so ten minutes of asking take a moment.
# shellcheck disable=SC2016  # the stand-in expands them, not this script
printf '#!/bin/sh\necho "sleep $*" >>"$STUB_LOG"\n' >"$work/stubs/sleep" && chmod +x "$work/stubs/sleep" || exit 1
export PATH="$work/stubs:$PATH"
export STATE_BUCKET=stub-bucket STATE_REGION=stub-region
export RED_HAT_PLAN_SECRET_ID=stub/red-hat-plan RED_HAT_DEPLOY_SECRET_ID=stub/red-hat-deploy
export PLAN_DIR="$work/plan" STUB_LOG="$work/calls.log" STUB_S3_DIR="$work/s3"
# The commit of the checkout and the newest commit of main, as the stand-in for git reports them.
# The tests may run in a copy that is not a Git checkout.
old_commit=1111111111111111111111111111111111111111 new_commit=3333333333333333333333333333333333333333
export STUB_CHECKOUT_COMMIT="$old_commit" STUB_NEWEST_COMMIT="$old_commit"
export STUB_STATE_JSON="$work/state.json" STUB_STATE_LIST="$work/state.list" STUB_PLAN_JSON
export STUB_REFRESHED_JSON="$work/refreshed.json"
export STUB_OUTPUTS_JSON="$work/outputs.json" STUB_TAGGED_JSON="$work/tagged.json" STUB_STDIN="$work/stdin"
export STUB_TAGGED_BY_ID_JSON="$work/tagged-by-id.json"
export STUB_NODES_JSON="$work/nodes.json" STUB_OPERATORS_JSON="$work/operators.json"
export STUB_APPLICATION_JSON="$work/application.json"
# No waiting in tests: one try, then the script gives up.
export WAIT_STEP_SECONDS=300 API_WAIT_SECONDS=0 LOGIN_WAIT_SECONDS=0 WORKERS_WAIT_SECONDS=0
export GITOPS_WAIT_SECONDS=0 SYNC_WAIT_SECONDS=0 OPERATORS_WAIT_SECONDS=0 ABSENCE_WAIT_SECONDS=0 APPLY_WAIT_SECONDS=0
export FIRST_ADMIN_WAIT_SECONDS=0 FIRST_ADMIN_ASK_SECONDS=0 REPO_SERVER_WAIT_SECONDS=0 AUTHORITY_WAIT_SECONDS=0
unset MAX_WORKERS ALLOWED_INSTANCE_TYPES SOURCE_COMMIT GITLAB_CI ROLE_SET_NAME
unset RHCS_CLIENT_ID RHCS_CLIENT_SECRET GITHUB_ACTIONS CONFIRM PLAN_SHA256 GITOPS_REPO_SECRET_ID KUBECONFIG
unset CI_JOB_TOKEN CI_SERVER_TLS_CA_FILE GITHUB_SHA CI_COMMIT_SHA GITHUB_REF GITHUB_TRIGGERING_ACTOR LIFECYCLE_ACTORS CLUSTER MAKEFLAGS MAKELEVEL

outputs() { # outputs <state> <version> [<workers that Terraform asked for, 2 without it>]
  printf '{"state":{"value":"%s"},"current_version":{"value":"%s"},"api_url":{"value":"https://api.stub.invalid:443"},"cluster_id":{"value":"stubclusterid"},"region":{"value":"stub-region"},"admin_secret_name":{"value":"rosa/demo/admin"},"oidc_config_id":{"value":"stuboidcid"},"workers":{"value":%s}}\n' "$1" "$2" "${3:-2}" >"$STUB_OUTPUTS_JSON"
}
listing() { jq -Rn '{ResourceTagMappingList: [inputs | select(. != "") | {ResourceARN: .}]}'; }
tagged() { # tagged <names that AWS still lists with this repository's tag...>
  printf '%s\n' "$@" | listing >"$STUB_TAGGED_JSON"
}
tagged_by_id() { # tagged_by_id <names that AWS still lists with the service's tag...>
  printf '%s\n' "$@" | listing >"$STUB_TAGGED_BY_ID_JSON"
}
nodes() { # nodes <Ready status of each node...>
  printf '%s\n' "$@" | jq -Rn '{items: [inputs | {metadata: {name: "node-\(input_line_number)"}, status: {conditions: [{type: "Ready", status: .}]}}]}' >"$STUB_NODES_JSON"
}
with_node() { # with_node <what the last node has besides its status, as JSON>
  jq --argjson more "$1" '.items[-1] *= $more' "$STUB_NODES_JSON" >"$work/nodes.new" && mv "$work/nodes.new" "$STUB_NODES_JSON"
}
operators() { # operators <Degraded status of the one operator>
  printf '{"items":[{"metadata":{"name":"monitoring"},"status":{"conditions":[{"type":"Available","status":"True"},{"type":"Degraded","status":"%s"}]}}]}\n' "$1" >"$STUB_OPERATORS_JSON"
}
application() { # application <sync> <health> <phase of the last operation>
  printf '{"metadata":{"uid":"stubuid","resourceVersion":"7","annotations":{"stub":"applied"}},"status":{"reconciledAt":"2026-01-01T00:00:00Z","sync":{"status":"%s","revision":"stubrevision"},"health":{"status":"%s"},"operationState":{"phase":"%s","message":"stub   message","syncResult":{"revision":"stubrefused"}},"conditions":%s}}\n' "$1" "$2" "$3" \
    "$([[ "$1" != Unknown ]] && echo '[]' || echo '[{"type":"ComparisonError","message":"stub   reason"}]')" >"$STUB_APPLICATION_JSON"
}
outputs ready 4.22.9 && tagged && tagged_by_id && nodes True True True && operators False && application Synced Healthy Succeeded

state() { # state <delete_protection> <resources left in state> [<delete_protection when read again>]
  printf '{"values":{"root_module":{"resources":[{"mode":"managed","type":"rhcs_cluster_rosa_hcp","values":{"id":"stubclusterid","delete_protection":%s,"cloud_region":"us-stub-1","aws_account_id":"000000000000"}},{"mode":"managed","type":"rhcs_rosa_oidc_config","values":{"id":"stuboidcid"}}]}}}\n' "$1" >"$STUB_STATE_JSON"
  printf '{"values":{"root_module":{"resources":[{"mode":"managed","type":"rhcs_cluster_rosa_hcp","values":{"id":"stubclusterid","delete_protection":%s,"cloud_region":"us-stub-1","aws_account_id":"000000000000"}},{"mode":"managed","type":"rhcs_rosa_oidc_config","values":{"id":"stuboidcid"}}]}}}\n' "${3:-$1}" >"$STUB_REFRESHED_JSON"
  : >"$STUB_STATE_LIST"
  for ((n = 0; n < $2; n++)); do echo "aws_iam_role.leftover[$n]" >>"$STUB_STATE_LIST"; done
}

failed=0
expect() { # expect <wanted exit status> <description> <command...>
  local wanted="$1" description="$2" got
  shift 2
  : >"$STUB_LOG"
  printf '%s\n' "$STUB_LOG" "$STUB_CHECKOUT_COMMIT" "$STUB_NEWEST_COMMIT" \
    "${STUB_FORGE_OUT_OF_REACH:-}" "${STUB_NO_MAIN:-}" "$native_git" "${STUB_CHANGED_FILES:-}" \
    "${STUB_IGNORED_FILES:-}" "${STUB_MARKED_FILES:-}" >"$work/stubs/git.fixtures"
  # No input: Bash reads its start-up files when its input is a network connection, as under ssh.
  "$@" >"$work/out.txt" 2>&1 </dev/null
  got=$?
  if grep -q 'stub-session-secret\|stub-session-token\|stub-id-token\|stub-gitlab-job-token' "$work/out.txt" ||
    grep -q 'stub-gitlab-job-token' "$STUB_LOG"; then
    echo "WRONG $description: the AWS session or the ID token was printed" && failed=1 && return
  fi
  if grep -q 'stub-repository-token' "$work/out.txt" "$STUB_LOG" ||
    { grep -q 'stub-admin-password' "$work/out.txt" && [[ "${GITHUB_ACTIONS:-}" != true ]]; } ||
    grep -q 'stub-admin-password' "$STUB_LOG"; then
    echo "WRONG $description: a cluster or repository credential was printed or put on a command line" && failed=1 && return
  fi
  if grep -q 'stub-secret-value' "$work/out.txt" && [[ "${GITHUB_ACTIONS:-}" != true ]]; then
    echo "WRONG $description: the secret was printed" && failed=1 && return
  fi
  if [[ "$got" -eq "$wanted" ]]; then echo "ok    $description"; else
    echo "WRONG $description: exit $got, wanted $wanted" && sed 's/^/        /' "$work/out.txt" && failed=1
  fi
}
# The next two run through "check", which ShellCheck cannot follow. Older versions report that as
# SC2317 and newer ones as SC2329, so both are named.
# shellcheck disable=SC2317,SC2329
called() { grep -q "^terraform .* $1" "$STUB_LOG"; }
# shellcheck disable=SC2317,SC2329
not_called() { ! called "$1"; }
# shellcheck disable=SC2317,SC2329
logged() { grep -q "$1" "$STUB_LOG"; }
# shellcheck disable=SC2317,SC2329
not_logged() { ! grep -q "$1" "$STUB_LOG"; }
# shellcheck disable=SC2317,SC2329
not_printed() { ! grep -q "$1" "$work/out.txt"; }
# shellcheck disable=SC2317,SC2329
asked() { [[ "$(grep -c '^oc patch application/cluster-config .*"operation"' "$STUB_LOG")" == "$1" ]]; } # so many syncs in one run
check() { # check <description> <command...>: a fact about the case that has just run
  local description="$1"
  shift
  if "$@"; then echo "ok      $description"; else echo "WRONG   $description" && failed=1; fi
}

# shellcheck disable=SC2317,SC2329
job_timeout_minutes() {
  local duration
  duration="$(awk -v level="$2" -v job="$3:" -v key="$4:" '
    match($0, /[^[:space:]]/) == level { selected = ($1 == job) }
    selected && $1 == key { print $2 }
  ' "$1")"
  if [[ "$4" == timeout-minutes && ! "$duration" =~ ^[1-9][0-9]{0,4}$ ]] ||
    [[ "$4" == timeout && ! "$duration" =~ ^[1-9][0-9]{0,4}[mh]$ ]]; then
    return 1
  fi
  if [[ "$duration" =~ ^([1-9][0-9]{0,4})([mh]?)$ ]]; then
    if [[ "${BASH_REMATCH[2]}" == h ]]; then
      echo "$((BASH_REMATCH[1] * 60))"
    else
      echo "${BASH_REMATCH[1]}"
    fi
  else
    return 1
  fi
}
# shellcheck disable=SC2317,SC2329
job_timeouts_fit() {
  local github_apply gitlab_apply github_destroy gitlab_destroy cluster_wait pool_wait session
  github_apply="$(job_timeout_minutes .github/workflows/apply.yml 3 apply timeout-minutes)" || return 1
  gitlab_apply="$(job_timeout_minutes ci/lifecycle.gitlab-ci.yml 1 apply timeout)" || return 1
  github_destroy="$(job_timeout_minutes .github/workflows/destroy.yml 3 destroy timeout-minutes)" || return 1
  gitlab_destroy="$(job_timeout_minutes ci/lifecycle.gitlab-ci.yml 1 destroy timeout)" || return 1
  cluster_wait="$(awk '$1 == "max_hcp_cluster_wait_timeout_in_minutes" && $2 == "=" { print $3 }' terraform/cluster/cluster.tf)"
  pool_wait="$(awk '$1 == "max_machinepool_wait_timeout_in_minutes" && $2 == "=" { print $3 }' terraform/cluster/cluster.tf)"
  session="$(sed -nE 's/^[[:space:]]*session_seconds[[:space:]]*=.*deploy[[:space:]]*=[[:space:]]*([0-9]+),.*$/\1/p' terraform/pipeline-trust/roles.tf)"
  [[ "$cluster_wait" =~ ^[1-9][0-9]{0,4}$ && "$pool_wait" =~ ^[1-9][0-9]{0,4}$ &&
    "$session" =~ ^[1-9][0-9]{0,5}$ ]] || return 1
  # Reserve 30 minutes for checkout, tools, sign-in and Terraform setup.
  (( github_apply == gitlab_apply && github_apply > cluster_wait + pool_wait + 30 &&
    github_destroy == gitlab_destroy && github_apply * 60 < session && github_destroy * 60 < session ))
}
check "apply exceeds the provider waits and setup, and both jobs fit inside the deploy session" job_timeouts_fit

# A parsed workflow can still give its quality job cloud-token rights or call the wrong Make target.
# shellcheck disable=SC2317,SC2329  # invoked by check
quality_github_permissions() {
  awk '
    /^[^[:space:]#]/ { in_permissions = ($0 == "permissions:") }
    /^[[:space:]]*permissions:/ { scopes++ }
    in_permissions && $0 !~ /^permissions:|^[[:space:]]*(#|$)/ {
      if ($0 == "  contents: read") read_only++; else unexpected++
    }
    END { exit !(scopes == 1 && read_only == 1 && unexpected == 0) }
  ' .github/workflows/check.yml
}
check "GitHub quality work can only read the checkout" quality_github_permissions
check "GitHub actually runs make check" grep -qx '        run: make check' .github/workflows/check.yml
# shellcheck disable=SC2016  # awk reads its fields and the literal workflow text
check "GitLab check actually runs make check" awk '
  /^[^[:space:]#]/ { in_check = ($0 == "check:") }
  in_check && $0 == "    - make check" { found++ }
  END { exit !(found == 1) }
' .gitlab-ci.yml

# The Tekton clone alone gets the private clone credential. The gate works in scratch, not on the shared clone.
# shellcheck disable=SC2016  # awk reads its fields and the literal workflow text
check "Tekton binds the private clone secret to the fetch task" awk '
  $0 == "        secretName: \"{{ git_auth_secret }}\"" { secret++ }
  $0 == "            workspace: repository-sign-in" && previous == "          - name: basic-auth" { bound++ }
  { previous = $0 }
  END { exit !(secret == 1 && bound == 1) }
' tekton/check.yaml
# shellcheck disable=SC2016  # awk reads its fields and the literal workflow text
check "Tekton copies the clone to scratch before running make check" awk '
  $0 == "                cp -R . \"$HOME/repository\"" { copy = NR }
  $0 == "                cd \"$HOME/repository\"" { enter = NR }
  $0 == "                make check" { run = NR }
  END { exit !(copy > 0 && copy < enter && enter < run) }
' tekton/check.yaml

# The credential guard of the quality gate. It gets an empty environment and an empty home folder
# of its own, because the machine that runs these tests may well hold a sign-in.
mkdir -p "$work/home"
# shellcheck disable=SC2317,SC2329
no_credentials() { # no_credentials [NAME=value to plant]
  env -i PATH="$PATH" HOME="$work/home" SERVICE_ACCOUNT_TOKEN_FILE="$work/token" STUB_LOG="$STUB_LOG" \
    STUB_HAS_IDENTITY="${STUB_HAS_IDENTITY:-}" STUB_STS_UNREACHABLE="${STUB_STS_UNREACHABLE:-}" "$@" scripts/no-credentials.sh
}
expect 0 "credential guard: nothing in the environment, in a file or from the machine" no_credentials
check "the AWS CLI's own limits for the machine's metadata were set" logged '^metadata timeout 1 attempts 1$'
expect 1 "credential guard: a variable is set" no_credentials AWS_ROLE_ARN=stub/role
# shellcheck disable=SC2016  # the single quotes are the point: nothing here may expand
check "the name was printed and the value was not" sh -c 'grep -q AWS_ROLE_ARN "$1" && ! grep -q stub/role "$1"' sh "$work/out.txt"
expect 1 "credential guard: a token that opens a cluster" no_credentials GITLAB_CLUSTER_TOKEN=stub/token
echo stub >"$work/token"
expect 1 "credential guard: a service-account token is mounted" no_credentials
rm -f "$work/token" && mkdir -p "$work/home/.aws" && echo "[default]" >"$work/home/.aws/credentials"
expect 1 "credential guard: a credentials file in the home folder" no_credentials
rm -rf "$work/home/.aws"
STUB_HAS_IDENTITY=true expect 1 "credential guard: the machine itself gives a role" no_credentials
check "the reason was shown" grep -q 'can sign in without being given anything' "$work/out.txt"
# A network error is not "no credentials": the question was not answered, so the job stops.
STUB_STS_UNREACHABLE=true expect 1 "credential guard: AWS cannot be reached" no_credentials
check "the reason was shown" grep -q 'could not say whether it can sign in' "$work/out.txt"

# The guard is the first step of every lifecycle job.
expect 1 "guard: no cluster name" scripts/guard.sh
CLUSTER='demo;id' expect 1 "guard: a name with a character that a shell would act on" scripts/guard.sh
check "the unchecked name was not printed" not_printed 'demo;id'
# make would read this name as a variable, build nothing and end green.
CLUSTER='a=b' expect 1 "guard: a name with an equals sign" scripts/guard.sh
CLUSTER=demo expect 0 "guard: outside GitHub, a good name is enough" scripts/guard.sh
export GITHUB_ACTIONS=true CLUSTER=demo GITHUB_REF=refs/heads/main GITHUB_TRIGGERING_ACTOR=octo-ann
LIFECYCLE_ACTORS="octo-ann octo-ben" expect 0 "guard: a listed person on main" scripts/guard.sh github
GITHUB_REF=refs/heads/try LIFECYCLE_ACTORS="octo-ann octo-ben" expect 1 "guard: a listed person on another branch" scripts/guard.sh github
LIFECYCLE_ACTORS="octo-ben octo-cy" expect 1 "guard: a person who is not listed" scripts/guard.sh github
LIFECYCLE_ACTORS="octo-anna octo-ben" expect 1 "guard: a name that is only the start of a listed name" scripts/guard.sh github
LIFECYCLE_ACTORS="" expect 1 "guard: an empty list" scripts/guard.sh github
LIFECYCLE_ACTORS="  octo-ben   octo-ann  " expect 0 "guard: untidy spacing in the list" scripts/guard.sh github
LIFECYCLE_ACTORS=$'octo-ben\nocto-ann' expect 0 "guard: one name on each line" scripts/guard.sh github
LIFECYCLE_ACTORS='*' expect 1 "guard: a star in the list matches nobody" scripts/guard.sh github
# A re-run by another person: GitHub keeps the first person in GITHUB_ACTOR.
GITHUB_ACTOR=octo-ann GITHUB_TRIGGERING_ACTOR=octo-cy LIFECYCLE_ACTORS="octo-ann" expect 1 "guard: a re-run by a person who is not listed" scripts/guard.sh github
unset GITHUB_ACTIONS CLUSTER GITHUB_REF GITHUB_TRIGGERING_ACTOR

# make pastes the name into a command line, so the Makefile must hand it on as one plain word.
# shellcheck disable=SC2016  # the single quotes are the point: nothing here may expand
expect 2 "make: a command inside the name is not run" make --no-print-directory 'cluster.$(touch planted).plan'
check "nothing was planted" test ! -e planted
expect 2 "make: a quote inside the name does not end the word" make --no-print-directory "cluster.x';touch planted;'.plan"
check "nothing was planted" test ! -e planted
expect 2 "make: nor does a double quote" make --no-print-directory 'cluster.x";touch planted;".plan'
check "nothing was planted" test ! -e planted

state false 0
STUB_PLAN_JSON=tests/plan-gate/refuse-subnets-changed.json
expect 1 "plan: a refused plan stops the job" scripts/run.sh demo.plan
check "the refused plan was not saved" test ! -d "$STUB_S3_DIR/stub-bucket/plans"
STUB_PLAN_JSON=tests/plan-gate/refuse-pools-and-control-plane-together.json
expect 1 "plan: the control plane and the pools in one change" scripts/run.sh demo.plan
check "the log says which goes first" grep -q '^Refused: rhcs_hcp_machine_pool.workers\["workers-0"\]: the control plane is still to go from 4.22.9 to 4.23.1, .*; upgrade the control plane alone, ' "$work/out.txt"
check "every pool was named" test "$(grep -c '^Refused: rhcs_hcp_machine_pool.workers\["workers-[012]"\]: ' "$work/out.txt")" -eq 3
check "that plan was not saved either" test ! -d "$STUB_S3_DIR/stub-bucket/plans"
STUB_PLAN_JSON=/dev/null expect 1 "plan: Terraform shows nothing, so the gate says nothing" scripts/run.sh demo.plan
check "a plan that the gate has not read was not saved" test ! -d "$STUB_S3_DIR/stub-bucket/plans"

STUB_PLAN_JSON=tests/plan-gate/pass-create.json
# The gate's limits come from variables, so a value that would switch the gate off stops the run.
MAX_WORKERS='"6"' expect 1 "plan: a worker limit given as text" scripts/run.sh demo.plan
check "terraform plan was not called" not_called "plan "
MAX_WORKERS='6 or true' expect 1 "plan: a worker limit that is an expression" scripts/run.sh demo.plan
ALLOWED_INSTANCE_TYPES='m7i.xlarge" or true' expect 1 "plan: a list of types with a quote" scripts/run.sh demo.plan
check "terraform plan was not called" not_called "plan "
MAX_WORKERS=7 expect 1 "plan: the environment cannot raise the approved worker limit" scripts/run.sh demo.plan
check "Terraform was not called for a raised worker limit" not_called "plan "
ALLOWED_INSTANCE_TYPES=m7i.xlarge,m7i.12xlarge expect 1 "plan: the environment cannot add an unapproved worker type" scripts/run.sh demo.plan
check "Terraform was not called for an expanded worker list" not_called "plan "
MAX_WORKERS=2 expect 1 "plan: the environment can tighten the approved worker limit" scripts/run.sh demo.plan
check "the narrower worker limit reached the gate" grep -q 'limit is 2' "$work/out.txt"
STUB_CHANGED_FILES=' M clusters/demo/cluster.tfvars' expect 1 "plan: a file that is not as its commit has it" scripts/run.sh demo.plan
check "the file was named" grep -qx ' M clusters/demo/cluster.tfvars' "$work/out.txt"
check "Terraform was not called for a changed checkout" not_called "plan "
STUB_CHANGED_FILES=unknown expect 1 "plan: Git cannot say whether the checkout is clean" scripts/run.sh demo.plan
check "Terraform was not called for an unclear checkout" not_called "plan "
for file in terraform/cluster/override.tf terraform/cluster/mine_override.tf.json terraform/cluster/mine.auto.tfvars; do
  STUB_IGNORED_FILES="$file" expect 1 "plan: Terraform would read $file, which Git ignores" scripts/run.sh demo.plan
  check "the file was named, and Terraform was not called" grep -qx "$file" "$work/out.txt"
  check "Terraform was not called for it" not_called "plan "
done
STUB_IGNORED_FILES=unknown expect 1 "plan: Git cannot say what it ignores" scripts/run.sh demo.plan
check "Terraform was not called then either" not_called "plan "
for mark in h S; do
  STUB_MARKED_FILES="$mark clusters/demo/cluster.tfvars" expect 1 "plan: Git was told not to look at a file ($mark)" scripts/run.sh demo.plan
  check "that file was named" grep -qx 'clusters/demo/cluster.tfvars' "$work/out.txt"
  check "Terraform was not called for a file that Git skips" not_called "plan "
done
STUB_MARKED_FILES=unknown expect 1 "plan: Git cannot say which files it skips" scripts/run.sh demo.plan
TF_VAR_worker_instance_type=m7i.xlarge expect 1 "plan: a value from the environment, which no commit shows" scripts/run.sh demo.plan
check "the variable was named" grep -q 'unset them: TF_VAR_worker_instance_type$' "$work/out.txt"
TF_CLI_ARGS_plan=-target=aws_iam_role.one expect 1 "plan: an option from the environment, which no commit shows" scripts/run.sh demo.plan
check "Terraform was not called for either" not_called "plan "
# Red Hat's list of the clusters with this name, with one that stands in the given AWS account.
clusters() { jq -nc --arg account "$1" '[{id: "stubbuilding", state: "installing", aws: {sts: {role_arn: "arn:aws:iam::\($account):role/installer"}}}] | {total: length, items: .}'; }
STUB_RED_HAT_LIST="$(clusters 000000000000)" expect 1 "plan: a new cluster, but Red Hat has one with this name already" scripts/run.sh demo.plan
check "it named that cluster" grep -qF 'has a cluster demo already, stubbuilding (installing), and this plan would build a second one, so it was not kept' "$work/out.txt"
check "that plan was not saved" test ! -d "$STUB_S3_DIR/stub-bucket/plans"
STUB_RED_HAT_LIST='{"total":1,"items":[{"id":"stubjustbegun"}]}' expect 1 "plan: a new cluster, and Red Hat has just begun one with this name" scripts/run.sh demo.plan
check "it named that one too" grep -qF 'has a cluster demo already, stubjustbegun (no state), and this plan would build a second one' "$work/out.txt"
for refusal in list sign-in; do
  STUB_RED_HAT_REFUSES="$refusal" expect 1 "plan: a new cluster, and Red Hat does not answer ($refusal)" scripts/run.sh demo.plan
  check "it says so" grep -q 'Red Hat did not say whether it has a cluster demo already' "$work/out.txt"
  check "that plan was not saved either" test ! -d "$STUB_S3_DIR/stub-bucket/plans"
done
expect 0 "plan: a good plan is saved" scripts/run.sh demo.plan
check "Red Hat was asked for the cluster's name" logged "^curl .*search=name = 'demo'"
check "the access token was not shown or put on a command line" test -z "$(grep -h stub-red-hat-token "$work/out.txt" "$STUB_LOG")"
check "plan reads the viewer credential" logged '^aws secretsmanager get-secret-value --secret-id stub/red-hat-plan '
check "plan never reads the writer credential" not_logged 'stub/red-hat-deploy'
good="$(cat "$PLAN_DIR/tfplan.sha256")"
saved="$STUB_S3_DIR/stub-bucket/plans/cluster-lifecycle/demo/$good"
check "the plan is in the state bucket under its checksum, with its commit" test -s "$saved/tfplan" -a -s "$saved/commit.txt"
check "no plan file stays on this machine" test ! -e "$PLAN_DIR/tfplan"

STUB_RED_HAT_LIST="$(clusters 111122223333)" expect 0 "plan: a new cluster, and one with its name in another AWS account" scripts/run.sh demo.plan
STUB_RED_HAT_LIST="$(clusters 000000000000)" STUB_PLAN_JSON=tests/plan-gate/pass-pool-version-change.json expect 0 "plan: the pools follow an upgraded control plane" scripts/run.sh demo.plan
check "for a cluster in the state, that question is not asked" not_logged '^curl .*search=name'
check "the summary names the three pools" grep -qx 'Plan: update 3' "$work/out.txt"

ROLE_SET_NAME=another-set expect 0 "plan: a second role set writes only under its own prefix" scripts/run.sh demo.plan
other_plan="$(cat "$PLAN_DIR/tfplan.sha256")"
check "the second role set owns a different plan key" test -e "$STUB_S3_DIR/stub-bucket/plans/another-set/demo/$other_plan/tfplan"
check "the second role set did not write into the default prefix" not_logged '^aws s3 cp .*s3://stub-bucket/plans/cluster-lifecycle/'
ROLE_SET_NAME='..' expect 1 "plan: an invalid role set stops before Terraform" scripts/run.sh demo.plan
check "Terraform was not called for the invalid role set" not_called "plan "

expect 1 "apply: no checksum given" scripts/run.sh demo.apply
check "terraform apply was not called" not_called "apply "
PLAN_SHA256=0000 expect 1 "apply: a value that is not a checksum" scripts/run.sh demo.apply
check "the state bucket was not asked" not_logged '^aws s3'
unknown=0000000000000000000000000000000000000000000000000000000000000000
PLAN_SHA256="$unknown" expect 1 "apply: a checksum that no saved plan has" scripts/run.sh demo.apply
check "terraform apply was not called" not_called "apply "
mkdir -p "$STUB_S3_DIR/stub-bucket/plans/cluster-lifecycle/demo/$unknown"
echo "another plan" >"$STUB_S3_DIR/stub-bucket/plans/cluster-lifecycle/demo/$unknown/tfplan"
PLAN_SHA256="$unknown" expect 1 "apply: a saved plan without the note of its commit" scripts/run.sh demo.apply
check "terraform apply was not called" not_called "apply "
cp "$saved/commit.txt" "$STUB_S3_DIR/stub-bucket/plans/cluster-lifecycle/demo/$unknown/"
PLAN_SHA256="$unknown" expect 1 "apply: an object whose content does not fit its name" scripts/run.sh demo.apply
check "terraform apply was not called" not_called "apply "
other_commit=2222222222222222222222222222222222222222
STUB_CHECKOUT_COMMIT="$other_commit" STUB_NEWEST_COMMIT="$other_commit" PLAN_SHA256="$good" expect 1 "apply: the plan was made from another commit" scripts/run.sh demo.apply
check "terraform apply was not called" not_called "apply "
STUB_PLAN_AGE=481 PLAN_SHA256="$good" expect 1 "apply: released, and begun only after more than eight hours" scripts/run.sh demo.apply
check "the log names both numbers" grep -q 'this plan is 481 minutes old, and it may be used for 480' "$work/out.txt"
check "terraform apply was not called" not_called "apply "
check "the plan and its time came in one question" test "$(grep -c '^aws s3api get-object .*tfplan' "$STUB_LOG")" -eq 1
STUB_PLAN_AGE=480.5 PLAN_SHA256="$good" expect 1 "apply: half a minute too late" scripts/run.sh demo.apply
check "terraform apply was not called" not_called "apply "
STUB_PLAN_AGE=-6 PLAN_SHA256="$good" expect 1 "apply: a plan from the future, because the runner's clock is wrong" scripts/run.sh demo.apply
check "it said what to do" grep -qF 'correct its clock, then start this job again' "$work/out.txt"
check "terraform apply was not called" not_called "apply "
STUB_PLAN_AGE=61 PLAN_VALID_MINUTES=60 PLAN_SHA256="$good" expect 1 "apply: a shorter time of your own" scripts/run.sh demo.apply
check "terraform apply was not called" not_called "apply "
STUB_PLAN_AGE=none PLAN_SHA256="$good" expect 1 "apply: AWS answers without a time" scripts/run.sh demo.apply
check "terraform apply was not called" not_called "apply "
PLAN_VALID_MINUTES=always PLAN_SHA256="$good" expect 1 "apply: the time is not a number" scripts/run.sh demo.apply
check "the state bucket was not asked" not_logged '^aws s3'
STUB_RED_HAT_LIST="$(clusters 000000000000)" PLAN_SHA256="$good" expect 1 "apply: since the plan was made, Red Hat has a cluster with this name" scripts/run.sh demo.apply
check "it named that cluster" grep -qF 'has a cluster demo already, stubbuilding (installing), and this plan would build a second one, so it was not applied' "$work/out.txt"
check "terraform apply was not called" not_called "apply "
for refusal in list sign-in; do
  STUB_RED_HAT_REFUSES="$refusal" PLAN_SHA256="$good" expect 1 "apply: a new cluster, and Red Hat does not answer ($refusal)" scripts/run.sh demo.apply
  check "it says so" grep -q 'Red Hat did not say whether it has a cluster demo already' "$work/out.txt"
  check "terraform apply was not called" not_called "apply "
done
check "the plan waits for the next try" test -s "$saved/tfplan"
STUB_PLAN_AGE=479.5 PLAN_SHA256="$good" expect 0 "apply: the reviewed plan, in its last minute" scripts/run.sh demo.apply
check "Red Hat was asked for the cluster's name once more" logged "^curl .*search=name = 'demo'"
check "terraform apply got the fetched plan file" called "apply .*/tfplan"
check "a plan for a new cluster does not wait for the state's lock" called "apply .*-lock-timeout=0s "
check "the log names the checksum of the applied plan" grep -q "^Applying the reviewed plan with the checksum $good for demo[.]$" "$work/out.txt"
check "apply reads the writer credential" logged '^aws secretsmanager get-secret-value --secret-id stub/red-hat-deploy '
check "apply never reads the viewer credential" not_logged 'stub/red-hat-plan'
check "the used plan was removed from the state bucket" test ! -e "$saved/tfplan"
PLAN_SHA256="$good" expect 1 "apply: the same plan a second time" scripts/run.sh demo.apply
expect 0 "plan: a second good plan" scripts/run.sh demo.plan
STUB_S3_REMOVE_FAILS=true PLAN_SHA256="$(cat "$PLAN_DIR/tfplan.sha256")" expect 0 "apply: the used plan cannot be removed, which is said and is not an error" scripts/run.sh demo.apply
check "the note was printed" grep -q 'could not be removed' "$work/out.txt"
check "this one does not wait for the lock either" called "apply .*-lock-timeout=0s "
check "a cluster without sign_in gets no temporary administrator" not_logged 'break_glass_credentials\|secret-id rosa/'
standing=tests/plan-gate/pass-pool-version-change.json # a plan that creates no cluster
STUB_S3_REMOVE_FAILS=true STUB_PLAN_AGE=479.5 STUB_PLAN_JSON="$standing" PLAN_SHA256="$(cat "$PLAN_DIR/tfplan.sha256")" expect 0 "apply: a change of the cluster that stands, in the plan's last minute" scripts/run.sh demo.apply
check "it waits for the state's lock only until the plan is too old" called "apply .*-lock-timeout=\([1-9]\|[1-5][0-9]\)s "
STUB_RED_HAT_LIST="$(clusters 000000000000)" STUB_PLAN_JSON="$standing" PLAN_SHA256="$(cat "$PLAN_DIR/tfplan.sha256")" expect 0 "apply: a change of the cluster that stands" scripts/run.sh demo.apply
check "for a cluster in the state, that question is not asked" not_logged '^curl .*search=name'
check "it waits for the state's lock for five minutes at most" called "apply .*-lock-timeout=300s "

# A cluster whose file sets sign_in: after the apply Red Hat is asked, once, for its temporary administrator.
with_sign_in() { # with_sign_in <first_admin>
  outputs ready 4.22.9
  jq --argjson number "$1" '. + {sign_in: {value: {pipeline_user: "stub-issuer#stub-subject", first_admin: $number}}}' "$STUB_OUTPUTS_JSON" >"$work/with" &&
    mv "$work/with" "$STUB_OUTPUTS_JSON"
}
# shellcheck disable=SC2317,SC2329
apply_again() { # a fresh plan, then its apply
  scripts/run.sh demo.plan >/dev/null 2>&1 && : >"$STUB_LOG" &&
    PLAN_SHA256="$(cat "$PLAN_DIR/tfplan.sha256")" scripts/run.sh demo.apply
}
# shellcheck disable=SC2317,SC2329
kept_quiet() { ! grep -q 'stub-first-administrator\|stub-red-hat-token\|stub-secret-value' "$work/out.txt" "$STUB_LOG"; }
# shellcheck disable=SC2317,SC2329
asked_times() { [[ "$(grep -c '^curl .* --data .*break_glass_credentials$' "$STUB_LOG")" == "$1" ]]; }
# shellcheck disable=SC2317,SC2329
asked_once() { asked_times 1; }
# shellcheck disable=SC2317,SC2329
ends_after_four_hours() {
  local end
  end="$(sed -n 's/^curl .*"expiration_timestamp":"\([^"]*\)".*/\1/p' "$STUB_LOG")"
  jq -en --arg end "$end" '($end | fromdate) - now | . > 4 * 3600 - 60 and . <= 4 * 3600' >/dev/null
}
# shellcheck disable=SC2317,SC2329
called_in_its_region() {
  logged '^aws secretsmanager get-secret-value --region stub-region --secret-id rosa/demo/admin ' &&
    logged '^aws secretsmanager put-secret-value --region stub-region --secret-id rosa/demo/admin '
}
with_sign_in 1
export STUB_CLUSTER_SECRET=nothing-stored
expect 0 "first administrator: the first apply" apply_again
check "Red Hat was asked for one, once" asked_once
check "AWS was asked in the cluster's region" called_in_its_region
check "it ends after four hours" ends_after_four_hours
check "its certificate lies in AWS beside the job's name" jq -e '. == {cluster_id: "stubclusterid", api_url: "https://api.stub.invalid:443", pipeline_user: "stub-issuer#stub-subject", first_admin: 1, first_kubeconfig: "stub-first-administrator"}' "$STUB_STDIN.stored"
check "neither it nor a secret was shown or put on a command line" kept_quiet
STUB_CLUSTER_SECRET="$(cat "$STUB_STDIN.stored")"
STUB_PLAN_JSON="$standing" expect 0 "first administrator: a later apply" apply_again
check "Red Hat was not asked again" not_logged '^curl '
STUB_CLUSTER_SECRET='{"api_url":' expect 1 "first administrator: AWS returned a cut stored record" apply_again
check "the next administrator was not requested" not_logged '/break_glass_credentials'
STUB_CLUSTER_SECRET="$(jq -c 'del(.first_kubeconfig)' "$STUB_STDIN.stored")" expect 0 "first administrator: the old record has no certificate" apply_again
check "one new certificate was requested" asked_once
with_sign_in 2
expect 0 "first administrator: a raised number" apply_again
check "Red Hat was asked for one, once" asked_once
check "AWS holds the new number" jq -e '.first_admin == 2' "$STUB_STDIN.stored"
with_sign_in 1
STUB_CLUSTER_SECRET="$(jq -c '.first_admin = 1 | .cluster_id = "another"' "$STUB_STDIN.stored")" expect 0 "first administrator: the cluster was made again" apply_again
check "Red Hat was asked for one, once" asked_once
STUB_PLAN_JSON="$standing" STUB_CLUSTER_SECRET=refused expect 1 "first administrator: AWS does not say what is stored" apply_again
check "Red Hat was not asked" not_logged '^curl '
export STUB_CLUSTER_SECRET=nothing-stored
rm -f "$STUB_STDIN.stored"
STUB_PLAN_JSON="$standing" STUB_RED_HAT_REFUSES=sign-in expect 1 "first administrator: Red Hat refuses the service account" apply_again
check "it says so" grep -q "Red Hat's sign-in service refused the service account" "$work/out.txt"
check "Red Hat was not asked for one" asked_times 0
STUB_RED_HAT_REFUSES=400 expect 1 "first administrator: Red Hat gives none in time" apply_again
check "Red Hat's code and reason were shown" grep -q 'error: 400; stub: not now' "$work/out.txt"
for answer in 401 403 500 502 gateway-503 gateway-408 lost; do
  STUB_RED_HAT_REFUSES="$answer" FIRST_ADMIN_ASK_SECONDS=60 expect 1 "first administrator: waiting does not help after $answer" apply_again
  check "Red Hat was asked for one, once" asked_once
  check "it says so" grep -q '^Stopped: Red Hat gave no temporary administrator: curl: ' "$work/out.txt"
done
STUB_SIGN_IN_AT_SECOND_TRY=true STUB_RED_HAT_REFUSES=lost FIRST_ADMIN_ASK_SECONDS=60 expect 1 "first administrator: the sign-in's own error does not hide a lost answer" apply_again
check "Red Hat was asked for one, once" asked_once
STUB_CERTIFICATE="" expect 1 "first administrator: the certificate is not signed in time" apply_again
check "its status was shown" grep -q 'its status is created' "$work/out.txt"
STUB_CERTIFICATE="" STUB_CERTIFICATE_STATUS=failed FIRST_ADMIN_WAIT_SECONDS=60 expect 1 "first administrator: Red Hat cannot sign the certificate" apply_again
check "it did not wait on" grep -q 'signed no certificate, its status is failed' "$work/out.txt"
check "nothing was stored" test ! -e "$STUB_STDIN.stored"
for end in 2099-01-01T00:00:00Z ""; do
  STUB_CERTIFICATE_ENDS="$end" expect 1 "first administrator: its end is ${end:-not named}" apply_again
  check "nothing was stored" test ! -e "$STUB_STDIN.stored"
  check "the way to end it was shown" grep -q 'rosa revoke break-glass-credentials -c demo' "$work/out.txt"
done
STUB_CERTIFICATE_ENDS="$(jq -rn 'now + 14400 | todate | sub("Z"; ".123456Z")')" expect 0 "first administrator: its end has parts of a second" apply_again
check "the log names its ID" grep -q 'Stored the temporary administrator stubcredential for' "$work/out.txt"
rm -f "$STUB_STDIN.stored"
STUB_CERTIFICATE_LATE=true FIRST_ADMIN_WAIT_SECONDS=60 expect 0 "first administrator: the certificate is signed at the second look" apply_again
check "its certificate lies in AWS" jq -e '.first_kubeconfig == "stub-first-administrator"' "$STUB_STDIN.stored"
rm -f "$STUB_STDIN.stored"
for answer in 400 408 409 429 503; do
  STUB_RED_HAT_REFUSES="$answer-once" FIRST_ADMIN_ASK_SECONDS=60 expect 0 "first administrator: $answer passes by itself" apply_again
  check "Red Hat was asked for one, twice" asked_times 2
  check "its certificate lies in AWS" jq -e '.first_kubeconfig == "stub-first-administrator"' "$STUB_STDIN.stored"
done
STUB_SECRET_WRITE_FAILS=true expect 1 "first administrator: AWS does not take the secret" apply_again
check "neither it nor a secret was shown or put on a command line" kept_quiet
unset STUB_CLUSTER_SECRET
outputs ready 4.22.9

# Plan and apply ask for the newest commit. GitHub and local use main. GitLab proves it can use
# a different default branch. Git sees no inherited configuration overrides.
# shellcheck disable=SC2317,SC2329
on_gitlab() { CI_JOB_TOKEN=stub-gitlab-job-token "$@" gitlab release/default https://gitlab.example.com/group/project; }
github=(GITHUB_ACTIONS=true GITHUB_REPOSITORY=owner/repository)
# shellcheck disable=SC2317,SC2329
on_github() { env "${github[@]}" "$@" github; }
expect 0 "plan on GitLab: the checkout is the newest commit" on_gitlab scripts/run.sh demo.plan
check "GitLab was asked for the newest commit of the default branch" logged '^git .*ls-remote -- https://gitlab.example.com/group/project[.]git refs/heads/release/default$'
check "only the job token reached the exact project through Git's credential helper" logged '^git verified the private ref credential environment$'
CI_SERVER_TLS_CA_FILE=/runner/authority.pem expect 0 "plan on GitLab: the server's certificate comes from an authority of its own" on_gitlab scripts/run.sh demo.plan
check "Git got the runner's file with this authority, and still nothing else" logged '^git verified the private ref credential environment, with the authority /runner/authority[.]pem$'
expect 1 "plan on GitLab: a missing job token stops before the remote read" \
  scripts/run.sh demo.plan gitlab release/default https://gitlab.example.com/group/project
check "the private ref was not read without the token" not_logged 'ls-remote'
check "Terraform was not called without the token" not_called "plan "
STUB_NEWEST_COMMIT="$new_commit" expect 1 "plan on GitLab: a retry of an old pipeline" on_gitlab scripts/run.sh demo.plan
check "terraform plan was not called" not_called "plan "
# The GitLab path uses its literal forge and leaves unrelated environment values out of git.
STUB_NEWEST_COMMIT="$new_commit" expect 1 "plan on GitLab: only the literal forge selects the commit check" \
  env GITHUB_ACTIONS=true GITHUB_API_URL=https://ignored.stub.invalid GIT_DIR=/ignored \
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.bare GIT_CONFIG_VALUE_0=true \
  CI_DEFAULT_BRANCH=unreviewed CI_PROJECT_URL=https://wrong.invalid/group/project \
  CI_JOB_TOKEN=stub-gitlab-job-token GIT_ASKPASS=/unreviewed UNRELATED_CREDENTIAL=foreign \
  scripts/run.sh demo.plan gitlab main https://gitlab.example.com/group/project
check "the stale checkout was still compared with the GitLab project URL" logged '^git .*ls-remote -- https://gitlab.example.com/group/project[.]git refs/heads/main$'
check "the Git child discarded other environment settings" logged '^git verified the private ref credential environment$'
check "GitHub's API was not asked" not_logged '^curl .*api.github.com/'
check "terraform plan was not called" not_called "plan "
expect 1 "plan: an unrecognised forge is refused" scripts/run.sh demo.plan unknown
STUB_NEWEST_COMMIT="$new_commit" expect 1 "plan on a laptop: a commit that is not the newest on main" scripts/run.sh demo.plan
STUB_NO_MAIN=true expect 1 "plan: the remote has no branch main" scripts/run.sh demo.plan
check "terraform plan was not called" not_called "plan "
STUB_FORGE_OUT_OF_REACH=true expect 1 "plan on GitLab: the forge does not answer" on_gitlab scripts/run.sh demo.plan
check "terraform plan was not called" not_called "plan "
STUB_NEWEST_COMMIT="$new_commit" PLAN_SHA256="$good" expect 1 "apply on GitLab: a retry of an old pipeline" on_gitlab scripts/run.sh demo.apply
check "the state bucket was not asked" not_logged '^aws s3'
GITHUB_ACTIONS=true GH_TOKEN=stub-job-token expect 0 "plan on GitHub: the checkout is the newest commit" on_github scripts/run.sh demo.plan
check "the job's token was not put on a command line" not_logged 'stub-job-token'
STUB_NEWEST_COMMIT="$new_commit" GH_TOKEN=stub-job-token expect 1 "plan on GitHub: a re-run of an old run" on_github scripts/run.sh demo.plan
check "terraform plan was not called" not_called "plan "
expect 1 "plan on GitHub: the job's token is missing" on_github scripts/run.sh demo.plan
GH_TOKEN=another-token expect 1 "plan on GitHub: GitHub refuses the token" on_github scripts/run.sh demo.plan
STUB_NEWEST_COMMIT="$new_commit" GH_TOKEN=stub-job-token PLAN_SHA256="$good" expect 1 "apply on GitHub: a re-run of an old run" on_github scripts/run.sh demo.apply
check "the state bucket was not asked" not_logged '^aws s3'

expect 1 "destroy: no confirmation" scripts/run.sh demo.destroy
CONFIRM="destroy other" expect 1 "destroy: confirmation names another cluster" scripts/run.sh demo.destroy
check "nothing was planned or destroyed" not_called "plan -destroy"
state true 0
CONFIRM="destroy demo" expect 1 "destroy: delete protection is on" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
# The last apply left protection off; the cluster as read again now has it on.
state false 0 true
CONFIRM="destroy demo" expect 1 "destroy: delete protection was turned on after the last apply" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
state false 2
CONFIRM="destroy demo" expect 1 "destroy: resources are left in state" scripts/run.sh demo.destroy
state false 0
CONFIRM="destroy demo" expect 0 "destroy: confirmed, unprotected, nothing left" scripts/run.sh demo.destroy
check "destroy reads the writer credential" logged '^aws secretsmanager get-secret-value --secret-id stub/red-hat-deploy '
check "destroy never reads the viewer credential" not_logged 'stub/red-hat-plan'
STUB_NEWEST_COMMIT="$new_commit" CONFIRM="destroy demo" expect 0 "destroy on GitLab: works from a commit that is no longer the newest" on_gitlab scripts/run.sh demo.destroy
check "the forge was not asked for the newest commit" not_logged 'ls-remote'
check "the destroy was planned with the cluster's inputs" called "plan -destroy .*-var-file=.*clusters/demo/cluster.tfvars"
check "the destroy plan that was read is the one applied" called "apply .*destroy.tfplan"
check "Red Hat's two IDs were printed before the destroy" grep -q 'cluster ID stubclusterid, OIDC configuration ID stuboidcid' "$work/out.txt"
check "AWS was asked, in the cluster's region, for this repository's tag" grep -q 'get-resources --region us-stub-1 --tag-filters Key=cluster,Values=demo' "$STUB_LOG"
check "AWS was asked for the service's tag with the cluster ID" grep -q 'get-resources --region us-stub-1 --tag-filters Key=api.openshift.com/id,Values=stubclusterid' "$STUB_LOG"
# Red Hat gives the same answer for a cluster that is gone and for one that this service account may not see.
echo '{"values":{"root_module":{"resources":[{"type":"rhcs_hcp_machine_pool"}]}}}' >"$STUB_REFRESHED_JSON"
for kind in "describe-instances i-worker" "describe-vpc-endpoints vpce-control-plane"; do
  STUB_RUNNING_KIND="${kind% *}" STUB_RUNNING="${kind#* }" CONFIRM="destroy demo" \
    expect 1 "destroy: Red Hat does not show the cluster, and AWS has ${kind#* }" scripts/run.sh demo.destroy
  check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
  check "it named what still runs" grep -q "stubclusterid to this service account.*${kind#* }.*unset RHCS_CLIENT_ID" "$work/out.txt"
done
check "AWS was asked in the cluster's region" logged '^aws ec2 describe-vpc-endpoints --region us-stub-1 '
STUB_EC2_READ_FAILS=true CONFIRM="destroy demo" expect 1 "destroy: Red Hat does not show the cluster, and AWS cannot be asked" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
for answer in '' null '{"InstanceIds":[]}' '["i-cut'; do
  STUB_EC2_ANSWER="$answer" CONFIRM="destroy demo" expect 1 "destroy: AWS did not supply a full resource list ($answer)" scripts/run.sh demo.destroy
  check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
done
STUB_ACCOUNT='' CONFIRM="destroy demo" expect 1 "destroy: AWS returned no account with status zero" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
# The old cluster is gone, but a new create with the same name was cut off: its roles are the ones in the state.
STUB_RED_HAT_LIST="$(clusters 000000000000)" CONFIRM="destroy demo" expect 1 "destroy: the state's cluster is gone, and Red Hat builds a new one with its name" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
check "it named the new cluster" grep -qF 'has a cluster demo, stubbuilding (installing), that the state does not hold' "$work/out.txt"
STUB_RUNNING_TAG=cluster, STUB_RUNNING_KIND=describe-instances STUB_RUNNING=i-new-worker CONFIRM="destroy demo" \
  expect 1 "destroy: the state's cluster is gone, and AWS has a machine of another one with its name" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
check "it named the machine" grep -q 'cluster=demo: i-new-worker' "$work/out.txt"
# The IDs come from the state's resources, because a create that failed can leave no outputs.
printf '{}\n' >"$STUB_OUTPUTS_JSON"
CONFIRM="destroy demo" expect 0 "destroy: the cluster was already deleted, and the rest goes" scripts/run.sh demo.destroy
check "it said so" grep -q 'stubclusterid, and AWS has no machine and no endpoint of it: it is gone' "$work/out.txt"
check "AWS was asked for the service's tag with the cluster ID" grep -q 'Key=api.openshift.com/id,Values=stubclusterid' "$STUB_LOG"
outputs ready 4.22.9
# The state names another place than the one where this run looks: there, "nothing found" says nothing.
state false 0
STUB_ACCOUNT=111122223333 CONFIRM="destroy demo" expect 1 "destroy: signed in to another AWS account than the cluster's" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
check "it named both" grep -q 'names the AWS account or region 000000000000 us-stub-1, but this run is signed in to 111122223333' "$work/out.txt"
sed -i.bak 's/us-stub-1/us-stub-2/' "$STUB_STATE_JSON"
CONFIRM="destroy demo" expect 1 "destroy: the region in the cluster's file was changed" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
# A create that was cut off: the state holds the roles, and Terraform never learned of the cluster.
roles_only() { # roles_only <account of the roles> [<region of the secret>]
  jq -n --arg account "$1" --arg region "${2:-us-stub-1}" '{values: {root_module: {resources: [
    {mode: "data", type: "aws_iam_role", values: {arn: "arn:aws:iam::444455556666:role/not-ours"}},
    {mode: "managed", type: "aws_iam_role", values: {arn: "arn:aws:iam::\($account):role/demo"}}, {mode: "managed", type: "aws_iam_role_policy_attachment", values: {}},
    {mode: "managed", type: "aws_secretsmanager_secret", values: {arn: "arn:aws:secretsmanager:\($region):\($account):secret:rosa/demo/admin"}}]}}}' | tee "$STUB_REFRESHED_JSON" >"$STUB_STATE_JSON"
}
roles_only 111122223333
CONFIRM="destroy demo" expect 1 "destroy: the roles in the state are another AWS account's" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
roles_only 000000000000 us-stub-2
CONFIRM="destroy demo" expect 1 "destroy: the secret in the state is another region's" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
roles_only 000000000000
STUB_RED_HAT_LIST="$(clusters 000000000000)" CONFIRM="destroy demo" expect 1 "destroy: Red Hat still builds a cluster that the state does not hold" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
check "it named the cluster and its state" grep -qF 'has a cluster demo, stubbuilding (installing), that the state does not hold' "$work/out.txt"
check "the access token was not shown or put on a command line" test -z "$(grep -h stub-red-hat-token "$work/out.txt" "$STUB_LOG")"
# The create was cut off a moment ago: the first look at Red Hat and AWS finds nothing yet.
# shellcheck disable=SC2317,SC2329
asked_again() { [[ "$(grep -c "search=name = 'demo'" "$STUB_LOG")" -ge 2 ]]; }
STUB_LISTED_LATE=true STUB_RED_HAT_LIST="$(clusters 000000000000)" CONFIRM="destroy demo" \
  expect 1 "destroy: Red Hat lists the new cluster only at the second look" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
check "it said for how long it asks" grep -q '^Red Hat does not show the state.* For 600 seconds, Red Hat and AWS are asked' "$work/out.txt"
STUB_LISTED_LATE=true STUB_RUNNING_KIND=describe-instances STUB_RUNNING=i-first-machine CONFIRM="destroy demo" \
  expect 1 "destroy: Red Hat lists none, and AWS has the first machine only at the second look" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
CONFIRM="destroy demo" expect 1 "destroy: nobody finds a cluster for the whole time, and the roles go" scripts/run.sh demo.destroy
check "both were asked again" asked_again
check "the roles went" called "apply .*destroy.tfplan"
for shorter in 0 599 0900; do
  CREATE_SETTLE_SECONDS="$shorter" CONFIRM="destroy demo" expect 1 "destroy: a wait of $shorter seconds is too short" scripts/run.sh demo.destroy
  check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
done
# shellcheck disable=SC2016
CREATE_SETTLE_SECONDS='a[$(touch planted)]' CONFIRM="destroy demo" expect 1 "destroy: a wait that hides a command" scripts/run.sh demo.destroy
check "the command did not run" test ! -e planted
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
for refused in sign-in list list-429 list-timeout; do
  STUB_RED_HAT_REFUSES="$refused" CONFIRM="destroy demo" expect 1 "destroy: the state holds no cluster, and Red Hat gives no answer ($refused)" scripts/run.sh demo.destroy
  check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
done
for answer in '{"kind":"Error"}' '{"total":2,"items":[]}' '{"total":0,"items":{}}' \
  '{"total":1,"items":[{}]}' '{"total":0,"items":[]} {"total":0,"items":[]}' 'no JSON'; do
  STUB_RED_HAT_LIST="$answer" CONFIRM="destroy demo" expect 1 "destroy: the state holds no cluster, and Red Hat's answer is no whole list" scripts/run.sh demo.destroy
  check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
done
STUB_RUNNING_KIND=describe-instances STUB_RUNNING=i-worker CONFIRM="destroy demo" \
  expect 1 "destroy: the state holds no cluster, Red Hat shows none, and AWS has a machine with its name" scripts/run.sh demo.destroy
check "the destroy plan was not applied" not_called "apply .*destroy.tfplan"
check "it named the machine" grep -q 'cluster=demo: i-worker' "$work/out.txt"
STUB_RED_HAT_LIST="$(clusters 111122223333)" CONFIRM="destroy demo" expect 1 "destroy: the state holds no cluster, and the name exists only in another AWS account" scripts/run.sh demo.destroy
check "the roles went" called "apply .*destroy.tfplan"
check "it said that no cluster ID was known" grep -q 'the state named no cluster ID' "$work/out.txt"
state false 0
tagged_by_id "stub:security-group/left-by-the-service"
CONFIRM="destroy demo" expect 1 "destroy: state is empty, and AWS still lists what the service created" scripts/run.sh demo.destroy
check "the leftover was named" grep -q 'stub:security-group/left-by-the-service' "$work/out.txt"
# AWS can keep the names of deleted resources on its tag list for hours.
arn=arn:aws:ec2:us-stub-1:000000000000:
tagged_by_id "${arn}instance/i-ended" "${arn}volume/vol-gone" "${arn}snapshot/snap-gone" "${arn}network-interface/eni-gone" "${arn}vpc-endpoint/vpce-ended" "${arn}security-group/sg-left"
export STUB_STANDING="i-ended=terminated vpce-ended=deleted"
CONFIRM="destroy demo" expect 0 "destroy: every name on AWS's tag list is gone in its own service" scripts/run.sh demo.destroy
check "it said how many names are stale" grep -q 'still shows 6 names, and each is gone in its own service' "$work/out.txt"
expect 0 "absence check: stale names, and no cluster ID" scripts/left-behind.sh demo us-stub-1
export STUB_STANDING="i-ended=terminated vpce-ended=deleting sg-left" STUB_SERVICE_GROUPS=sg-left
CONFIRM="destroy demo" expect 1 "destroy: a security group of the service still stands among stale names" scripts/run.sh demo.destroy
check "the group was named" grep -q '  arn:.*security-group/sg-left' "$work/out.txt"
check "the command that removes that one group was printed" grep -qF 'aws ec2 delete-security-group --region us-stub-1 --group-id sg-left' "$work/out.txt"
check "and it was not run" not_logged 'delete-security-group'
check "the network of that group was named" grep -qF 'sg-left in the network vpc-stub1' "$work/out.txt"
check "an endpoint that is still being deleted was named" grep -q '  arn:.*vpc-endpoint/vpce-ended' "$work/out.txt"
check "a stale name was not" not_printed 'vol-gone'
check "it asks for the networks that name the group" grep -qF 'aws ec2 describe-security-group-references --region us-stub-1 --group-id sg-left' "$work/out.txt"
check "it asks for the networks that the group was shared with" grep -qF 'aws ec2 describe-security-group-vpc-associations --region us-stub-1 --filters Name=group-id,Values=sg-left' "$work/out.txt"
check "without a volume or a snapshot, nothing is said about data" not_printed 'data of your applications'
tagged_by_id "${arn}volume/vol-kept" "${arn}snapshot/snap-kept" "${arn}snapshot/snap-gone" "${arn}security-group/sg-left"
export STUB_STANDING="vol-kept=available snap-kept=completed sg-left"
ABSENCE_WAIT_SECONDS=2 WAIT_STEP_SECONDS=1 CONFIRM="destroy demo" expect 1 "destroy: a volume and a snapshot with data are left" scripts/run.sh demo.destroy
check "at the start of its wait, it says once why it waits" test "$(grep -c '^Still in AWS for demo: 3[.] .* up to 2 seconds.$' "$work/out.txt")" = 1
data="$(sed -n '/^These can hold the data/,/^The service made/p' "$work/out.txt" | grep '^  ')"
check "both are named as data, and nothing else is" test "$data" = $'  snapshot snap-kept\n  volume vol-kept'
check "no command deletes either" not_printed 'delete-[vs][on]'
export STUB_STANDING="i-ended=terminated vpce-ended=deleting sg-left"
STUB_EC2_READ_FAILS=true CONFIRM="destroy demo" expect 1 "destroy: EC2 refuses the read, which is not 'gone'" scripts/run.sh demo.destroy
check "nothing was reported as gone" not_printed 'gone in its own service'
# A name is no proof: another cluster could carry the same one. A command is printed only for a group whose own
# tag in EC2 holds this cluster's ID.
tagged "${arn}security-group/sg-namesake" && tagged_by_id "${arn}security-group/sg-left"
export STUB_STANDING="sg-namesake sg-left"
CONFIRM="destroy demo" expect 1 "destroy: a group that shares only the cluster's name stands beside the service's own" scripts/run.sh demo.destroy
check "the namesake was named" grep -q '  arn:.*security-group/sg-namesake' "$work/out.txt"
# In run order: the sure list, the warning, the list by name. A rebuilt cluster would stand in the last one.
by_name() { sed -n '/^These carry the name demo/,/^Stopped:/p' "$work/out.txt"; }
check "and it stands under the warning of a new cluster with this name" grep -q '  arn:.*security-group/sg-namesake' <(by_name)
check "the namesake is not also listed as a resource of the old cluster" test "$(grep -c '  arn:.*security-group/sg-namesake' "$work/out.txt")" = 1
check "the service's own group does not" test -z "$(by_name | grep '  arn:.*sg-left')"
check "it said why there is no command for it" grep -qF 'sg-namesake does not carry the tag api.openshift.com/id=stubclusterid' "$work/out.txt"
check "no command removes the namesake" not_printed 'delete-security-group .*sg-namesake'
check "the command for the service's own group was printed" grep -qF 'delete-security-group --region us-stub-1 --group-id sg-left' "$work/out.txt"
expect 1 "absence check: a group, and no cluster ID" scripts/left-behind.sh demo us-stub-1
check "without an ID, everything stands under that warning" grep -q '  arn:.*security-group/sg-namesake' <(by_name)
check "without an ID there is no command at all" not_printed 'delete-security-group'
tagged
STUB_SERVICE_GROUPS="" expect 1 "absence check: EC2 does not show the tag that the tag list named" scripts/left-behind.sh demo us-stub-1 stubclusterid
check "then there is no command either" not_printed 'delete-security-group'
check "a list by the ID alone needs no such warning" not_printed '^These carry the name'
unset STUB_STANDING STUB_SERVICE_GROUPS
# A second destroy, after a first one that emptied the state and stopped at a leftover: the state is empty,
# so there is no cluster ID, and the leftover of the service cannot be seen from here.
tagged_by_id "stub:security-group/left-by-the-service"
echo '{"format_version":"1.0"}' | tee "$STUB_STATE_JSON" >"$STUB_REFRESHED_JSON"
CONFIRM="destroy demo" expect 1 "destroy: the state names no cluster ID, which is not 'nothing left'" scripts/run.sh demo.destroy
check "an empty state has nothing to lose, so nobody was asked twice" not_printed 'whose create was cut off'
check "what the state still held was removed first" called "apply .*destroy.tfplan"
check "this repository's tag was still asked for" grep -q 'Key=cluster,Values=demo' "$STUB_LOG"
check "it named the read that finds the rest" grep -qF 'scripts/left-behind.sh demo us-stub-1 <cluster-id>' "$work/out.txt"
expect 1 "absence check: that read finds the leftover of the service" scripts/left-behind.sh demo us-stub-1 stubclusterid
state false 0
tagged_by_id && tagged "stub:secret/still-there"
CONFIRM="destroy demo" expect 1 "destroy: state is empty, and AWS still lists a resource of this repository" scripts/run.sh demo.destroy
STUB_TAG_READ_FAILS=true CONFIRM="destroy demo" expect 1 "destroy: the tag read fails, which is not 'nothing found'" scripts/run.sh demo.destroy
check "nothing was reported as absent" not_printed 'AWS lists nothing'
tagged
expect 2 "absence check: a name that is not a cluster name" scripts/left-behind.sh 'demo;id' us-stub-1
expect 2 "absence check: no region" scripts/left-behind.sh demo
expect 2 "absence check: a region that is not a region" scripts/left-behind.sh demo 'us-east-1;id'
expect 2 "absence check: an ID that is not a cluster ID" scripts/left-behind.sh demo us-stub-1 'x y'
# shellcheck disable=SC2016  # the single quotes are the point: nothing here may expand
ABSENCE_WAIT_SECONDS='a[$(touch planted)]' expect 2 "absence check: a wait limit that hides a command" scripts/left-behind.sh demo us-stub-1
check "nothing was planted" test ! -e planted
printf '%s\n' '{"PaginationToken":"more","ResourceTagMappingList":[]}' >"$STUB_TAGGED_JSON"
expect 1 "absence check: AWS did not finish its pagination" scripts/left-behind.sh demo us-stub-1
printf '%s\n' '{"ResourceTagMappingList":[{}]}' >"$STUB_TAGGED_JSON"
expect 1 "absence check: AWS returned a row without an ARN" scripts/left-behind.sh demo us-stub-1
tagged "${arn}instance/i-empty"
for answer in '' null '[null]' '[""]' '["run' '{"Reservations":[]}'; do
  STUB_STANDING=i-empty STUB_STATE_ANSWER="$answer" expect 1 "absence check: EC2 returned no list of states for a named instance ($answer)" scripts/left-behind.sh demo us-stub-1
  check "it did not count as gone" not_printed 'gone in its own service'
done
STUB_STANDING='i-empty=running' expect 1 "absence check: the instance runs" scripts/left-behind.sh demo us-stub-1
STUB_STANDING='i-empty=' expect 0 "absence check: EC2 knows the ended instance's ID, and lists nothing under it" scripts/left-behind.sh demo us-stub-1
tagged
expect 0 "absence check: run by itself with a name and a region" scripts/left-behind.sh demo us-stub-1
check "it said that the service's resources were not asked for" grep -q 'No cluster ID was given' "$work/out.txt"
expect 0 "absence check: run by itself with name, region and ID" scripts/left-behind.sh demo us-stub-1 stubclusterid

# Bootstrap and verify. The tests use a copy of the repository and set the address in the root
# Application themselves, first the placeholder and then a made-up one, so that they still pass
# once your own address is in the file.
cp -R clusters scripts bootstrap terraform Makefile "$work/" 2>/dev/null
repository_address() { sed -i.bak "s|^\( *repoURL:\).*|\1 $1|" "$work/clusters/demo/root-application.yaml"; }
filled="$work/scripts/run.sh"
repository_address '<url-of-this-repository>'
STUB_PLAN_JSON="$PWD/tests/plan-gate/pass-create.json" expect 0 "plan: the root Application still has the placeholder address" "$filled" demo.plan
check "the log says so before anything costs money" grep -q '^Before you release the apply: put this repository' "$work/out.txt"
check "and nothing of its folder, which is right" not_printed 'names no folder below'
sed -i.bak 's|^\( *path:\) clusters/demo/|\1 clusters/first/|' "$work/clusters/demo/root-application.yaml"
STUB_PLAN_JSON="$PWD/tests/plan-gate/pass-create.json" expect 0 "plan: the root Application names the folder of another cluster" "$filled" demo.plan
check "the log asks whether that is meant" grep -q '^Before you release the apply: .* names no folder below clusters/demo/' "$work/out.txt"
sed -i.bak 's|^\( *path:\) clusters/first/|\1 clusters/demo/|' "$work/clusters/demo/root-application.yaml"
expect 1 "bootstrap: the placeholder address is still in the root Application" "$filled" demo.bootstrap
check "the cluster was not touched" test ! -s "$STUB_LOG"
repository_address https://git.stub.invalid/group/project.git
STUB_API_OUT_OF_REACH=true expect 1 "bootstrap: the runner cannot reach the cluster's API" "$filled" demo.bootstrap
check "the reason was shown" grep -q 'Could not resolve host' "$work/out.txt"
check "no sign-in was tried" not_logged '^oc login'
STUB_CLUSTER_SECRET=nothing-stored expect 1 "bootstrap: AWS knows no sign-in in this region" "$filled" demo.bootstrap
check "it names the region as the likely reason" grep -q "export AWS_REGION" "$work/out.txt"
STUB_LOGIN_REFUSES=true expect 1 "bootstrap: the cluster refuses the sign-in" "$filled" demo.bootstrap
check "nothing was applied" not_logged '^oc apply'
nodes True False False
expect 1 "bootstrap: fewer than two workers are Ready" "$filled" demo.bootstrap
check "nothing was applied" not_logged '^oc apply'
nodes True True True
STUB_APPLY_FAILS=true expect 1 "bootstrap: the Operator cannot be applied" "$filled" demo.bootstrap
check "the reason was shown" grep -q 'no such host' "$work/out.txt"
check "the root Application was not applied" not_logged 'root-application.yaml'
STUB_GITOPS_MISSING=true expect 1 "bootstrap: the Argo CD instance does not appear" "$filled" demo.bootstrap
check "the root Application was not applied" not_logged 'root-application.yaml'
application Synced Healthy Failed
SYNC_WAIT_SECONDS=60 expect 0 "bootstrap: a commit was taken back, and the last operation is still the failed one" "$filled" demo.bootstrap
check "it starts one sync" asked 1
check "the log says once that it has started it" test "$(grep -c '^Argo CD.s last sync failed for another commit[.] Bootstrap has started one' "$work/out.txt")" = 1
# shellcheck disable=SC2016  # jq's own variables
check "of the commit that stands, with its own name, and only if nobody has changed the object" \
  jq -Re 'sub("^oc patch application/.* -p "; "") | fromjson | .operation.initiatedBy.username as $name | ($name | test("^bootstrap 20[0-9TZ:-]+$"))
    and . == {metadata: {resourceVersion: "7"}, operation: {initiatedBy: {username: $name}, sync: {revision: "stubrevision", syncOptions: null}}}' \
  <(grep '^oc patch application/.*"operation"' "$STUB_LOG")
application Synced Healthy Error && jq '.spec.syncPolicy.syncOptions = ["ServerSideApply=true"]' "$STUB_APPLICATION_JSON" >"$work/more.json" && mv "$work/more.json" "$STUB_APPLICATION_JSON"
STUB_APPLICATION_CHANGED=true SYNC_WAIT_SECONDS=60 expect 0 "bootstrap: Argo CD changes the Application between the read and the sync" "$filled" demo.bootstrap
check "the first sync is refused, and the second goes" asked 2
check "with the Application's own options" logged '"syncOptions":\["ServerSideApply=true"\]'
application Synced Healthy Failed
STUB_SYNC_ENDS=Failed SYNC_WAIT_SECONDS=2 expect 1 "bootstrap: its own sync fails as well" "$filled" demo.bootstrap
check "it starts no second one" asked 1
check "the last line is Argo CD's reason" grep -q '^Last answer: The last sync ended as Failed: stub message' "$work/out.txt"
SYNC_WAIT_SECONDS=2 expect 1 "bootstrap: the next job, after that failure" "$filled" demo.bootstrap
check "it starts no other sync of this commit" asked 0
check "it says so" grep -q '^Last answer: .* Bootstrap starts no other sync of this commit' "$work/out.txt"
change() { jq "$1" "$STUB_APPLICATION_JSON" >"$work/more.json" && mv "$work/more.json" "$STUB_APPLICATION_JSON"; }
change '.status.sync.revision = "stubnext"'
SYNC_WAIT_SECONDS=60 expect 0 "bootstrap: a person has merged another commit since" "$filled" demo.bootstrap
check "that one gets its sync" asked 1
for unknown in .status.sync.revision .status.operationState.syncResult; do
  application Synced Healthy Failed && change "del($unknown)"
  expect 1 "bootstrap: Argo CD does not name both commits ($unknown)" "$filled" demo.bootstrap
  check "it starts no sync" asked 0
done
for case in "OutOfSync Healthy Failed" "Unknown Healthy Failed" "Synced Healthy Running" "Synced Progressing Succeeded"; do
  # shellcheck disable=SC2086  # three words on purpose
  application $case
  expect 1 "bootstrap: Argo CD says $case" "$filled" demo.bootstrap
  check "it starts no sync" asked 0
done
application Synced Healthy Failed && jq '.operation = {sync: {}}' "$STUB_APPLICATION_JSON" >"$work/more.json" && mv "$work/more.json" "$STUB_APPLICATION_JSON"
expect 1 "bootstrap: somebody has asked for a sync already" "$filled" demo.bootstrap
check "it starts no other one" asked 0
application Unknown Healthy Succeeded
expect 1 "bootstrap: Argo CD cannot read Git" "$filled" demo.bootstrap
check "its own words are the last line" grep -q '^Last answer: Argo CD cannot compare the cluster with Git: stub reason' "$work/out.txt"
application Synced Progressing Succeeded
expect 1 "bootstrap: Healthy is still missing" "$filled" demo.bootstrap
check "without advice, the last line is what Argo CD reports" grep -q '^Last answer: .*"health":"Progressing"' "$work/out.txt"
STUB_PODS=no expect 1 "bootstrap: Healthy is still missing, and the job may not look at the pods" "$filled" demo.bootstrap
check "the last line says so, and what Argo CD reports" grep -q '^Last answer: This job could not read the pods in: openshift-gitops, shop | .*"health":"Progressing"' "$work/out.txt"
application Synced Healthy Succeeded
wrong='{"status": {"sync": {"status": "Unknown"}, "conditions": [{"type": "ComparisonError", "message": "authentication required"}]}}'
STUB_LOOK_SHOWS="$wrong" expect 1 "bootstrap: a new password for Git is wrong, and Argo CD's last answer came with the old one" "$filled" demo.bootstrap
check "it waits for the new answer" grep -q '^Last answer: Argo CD cannot compare the cluster with Git: authentication required' "$work/out.txt"
check "it asks after the root Application, so after the credential too" test "$(grep -E '^oc (apply|patch application/cluster-config) ' "$STUB_LOG" | tail -n 1 | cut -d ' ' -f 2)" = patch
check "for a new look at Git, not at a stored copy" logged '^oc patch application/cluster-config .*"/metadata/annotations/argocd.argoproj.io~1refresh","value":"hard"}\]$'
application Synced Healthy Succeeded
STUB_LOOK_LATE=true STUB_LOOK_SHOWS="$wrong" SYNC_WAIT_SECONDS=2 expect 1 "bootstrap: the same, and Argo CD takes its time" "$filled" demo.bootstrap
check "the old answer does not count" grep -q '^Last answer: Argo CD cannot compare the cluster with Git: authentication required' "$work/out.txt"
application Synced Healthy Failed
STUB_NO_LOOK=true expect 1 "bootstrap: Argo CD does not look at all" "$filled" demo.bootstrap
check "it says so" grep -q '^Last answer: Argo CD has not looked at Git again since this job asked for it' "$work/out.txt"
check "and starts no sync on an old answer" asked 0
for state in Succeeded Failed; do
  application Synced Healthy "$state"
  STUB_MARK_LOST=true expect 1 "bootstrap: somebody takes the mark away, Argo CD does not look, and the last sync is $state" "$filled" demo.bootstrap
  check "it says so" grep -q '^Last answer: Argo CD has not looked at Git again since this job asked for it' "$work/out.txt"
  check "and starts no sync on an old answer" asked 0
done
application Synced Healthy Succeeded
STUB_LOOK_SHOWS="$(jq -c '.status.reconciledAt = "2026-01-01T00:00:00Z"' <<<"$wrong")" expect 1 "bootstrap: Argo CD cannot even begin to look, and notes no time" "$filled" demo.bootstrap
check "its reason is an answer too" grep -q '^Last answer: Argo CD cannot compare the cluster with Git: authentication required' "$work/out.txt"
application Synced Healthy Succeeded
STUB_OTHER_LOOK=true expect 1 "bootstrap: a look that had begun before the question ends after it" "$filled" demo.bootstrap
check "that is not the answer" grep -q '^Last answer: Argo CD has not looked at Git again since this job asked for it' "$work/out.txt"
application Synced Healthy Succeeded && change '.metadata.annotations["argocd.argoproj.io/refresh"] = "normal"'
expect 1 "bootstrap: Argo CD does not answer somebody's earlier question" "$filled" demo.bootstrap
check "it says so" grep -q 'Argo CD has not answered an earlier question' "$work/out.txt"
check "and does not mix its own with it" not_logged '^oc patch application/'
application Synced Healthy Succeeded && change '.metadata.annotations["argocd.argoproj.io/refresh"] = "normal"'
STUB_LOOK_LATE=true SYNC_WAIT_SECONDS=60 expect 0 "bootstrap: an earlier question gets its answer, and then this job asks" "$filled" demo.bootstrap
check "a second passes before the question, because Argo CD notes whole seconds" test "$(grep -B 1 '^oc patch application/' "$STUB_LOG" | head -n 1)" = "sleep 1"
for between in question replacement look; do
  application Synced Healthy Succeeded
  STUB_BETWEEN="$between" SYNC_WAIT_SECONDS=10 expect 0 "bootstrap: a $between comes between its look and its own question" "$filled" demo.bootstrap
  check "the cluster refuses the first one, and it looks and asks again" test "$(grep -c '^oc patch application/' "$STUB_LOG")" = 2
  application Synced Healthy Succeeded
  STUB_BETWEEN="$between" STUB_NO_LOOK=true expect 1 "bootstrap: the same, and Argo CD does not look" "$filled" demo.bootstrap
done
check "a look that is later than the first read, but was not asked for, is not the answer" grep -q '^Last answer: Argo CD has not looked at Git again since this job asked for it' "$work/out.txt"
for state in Succeeded Failed; do
  application Synced Healthy "$state"
  STUB_BETWEEN=look STUB_MARK_LOST=true expect 1 "bootstrap: Argo CD looks before the question and not after it, somebody takes the mark away, and the state is $state" "$filled" demo.bootstrap
  check "that earlier look is not the answer" grep -q '^Last answer: Argo CD has not looked at Git again since this job asked for it' "$work/out.txt"
  check "and it starts no sync" asked 0
done
application Synced Healthy Succeeded && change 'del(.status)'
STUB_MARK_LOST=true expect 1 "bootstrap: Argo CD has never looked, and does not look now" "$filled" demo.bootstrap
check "it says so" grep -q '^Last answer: Argo CD has not looked at Git again since this job asked for it' "$work/out.txt"
for state in Succeeded Failed; do
  application Synced Healthy "$state"
  STUB_REPLACED=true expect 1 "bootstrap: after the question, the Application is created anew, and reports a later look and $state" "$filled" demo.bootstrap
  check "that is not the answer" grep -q '^Last answer: Somebody has deleted the Application cluster-config and created it again' "$work/out.txt"
  check "and it starts no sync there" asked 0
done
application Synced Healthy Succeeded && change 'del(.status.reconciledAt)'
expect 0 "bootstrap: Argo CD has never looked before" "$filled" demo.bootstrap
for job in bootstrap verify; do
  application Synced Healthy Succeeded && change 'del(.status.operationState)'
  expect 0 "$job: the Application is new, the cluster matches Git, and Argo CD needs no sync" "$filled" "demo.$job"
  application OutOfSync Healthy Succeeded && change 'del(.status.operationState)'
  expect 1 "$job: the Application is new, and its first sync has not begun" "$filled" "demo.$job"
  application Synced Healthy Succeeded && change 'del(.status.operationState) | .operation = {sync: {}}'
  expect 1 "$job: the same, and somebody has asked for a sync" "$filled" "demo.$job"
done
application Synced Healthy Succeeded && change '.operation = {sync: {}}'
expect 1 "bootstrap: a sync is asked for and has not begun" "$filled" demo.bootstrap
check "the report says so" grep -q '^Last answer: .*"operation":"Requested"' "$work/out.txt"
application Synced Healthy Running && change '.operation = {sync: {}}'
expect 1 "bootstrap: that sync runs" "$filled" demo.bootstrap
check "the report says so" grep -q '^Last answer: .*"operation":"Running"' "$work/out.txt"
application Synced Progressing Succeeded
pod() { # pod <name> <phase> <Ready> [<why its container waits>]
  jq -nc --arg name "$1" --arg phase "$2" --arg ready "$3" --arg why "${4:-}" '{metadata: {name: $name, namespace: "shop"},
    status: {phase: $phase, conditions: [{type: "Ready", status: $ready}], containerStatuses: [{state: (if $why == "" then {running: {}} else {waiting: {reason: $why}} end)}]}}'
}
STUB_PODS_REFUSED=openshift-gitops STUB_PODS="$({ pod web Running True && pod migrate Succeeded False && pod orders Running False && pod cache Running False CrashLoopBackOff && pod report Pending False; } | jq -sc '{items: .}')" \
  expect 1 "bootstrap: pods of an Application do not get ready" "$filled" demo.bootstrap
check "the last line names them, only them, and the namespace that the job may not read" grep -qF "Last answer: These pods are not ready, and oc logs or oc describe pod says why: orders in shop (runs, but is not ready), cache in shop (CrashLoopBackOff), report in shop (Pending) | This job could not read the pods in: openshift-gitops | {" "$work/out.txt"
application Synced Healthy Succeeded
expect 0 "bootstrap: a public repository, no credential" "$filled" demo.bootstrap
check "the password reached oc on standard input" grep -qx 'stub-admin-password' "$STUB_STDIN.login"
check "the session was closed at the end" grep -q '^oc logout' "$STUB_LOG"
check "no repository secret was applied" not_logged '^oc apply .*-f -'
check "without a submodule, Argo CD's settings stay as they are" not_logged '^oc patch argocd/'
touch "$work/.gitmodules"
argocd() { printf '{"metadata": {"resourceVersion": "77"}, "spec": %s}\n' "$1" >"$STUB_STDIN.argocd"; } # argocd <what is set already>
# shellcheck disable=SC2317,SC2329
repo_server_env() { [[ "$(jq -r '[.spec.repo.env[] | "\(.name)=\(.value)"] | join(" ")' "$STUB_STDIN.argocd")" == "$1" ]]; }
off=ARGOCD_GIT_MODULES_ENABLED=false
argocd '{}'
expect 0 "bootstrap: the shared code is a submodule" "$filled" demo.bootstrap
check "Argo CD leaves submodules alone" repo_server_env "$off"
# shellcheck disable=SC2317,SC2329
submodules_first() { awk '/^oc patch argocd/ { off = NR } /^oc rollout status/ && off { out = NR } /^oc apply .*root-application/ { sync = NR } END { exit !(out && out < sync) }' "$STUB_LOG"; }
check "that was rolled out before its first sync" submodules_first
expect 0 "bootstrap: once more, with that setting in place" "$filled" demo.bootstrap
check "the setting is there once" repo_server_env "$off"
argocd '{"repo": {"replicas": 2}}'
expect 0 "bootstrap: a submodule, and the repo server has a setting of another kind" "$filled" demo.bootstrap
check "both are there" jq -e '.spec.repo == {replicas: 2, env: [{name: "ARGOCD_GIT_MODULES_ENABLED", value: "false"}]}' "$STUB_STDIN.argocd"
proxy='{"name": "HTTPS_PROXY", "value": "http://proxy.stub.invalid"}'
argocd '{"repo": {"env": ['"$proxy"', {"name": "ARGOCD_GIT_MODULES_ENABLED", "value": "true"}]}}'
expect 0 "bootstrap: a submodule, a proxy, and submodules were on" "$filled" demo.bootstrap
check "the proxy stayed" repo_server_env "HTTPS_PROXY=http://proxy.stub.invalid $off"
check "the proxy's address was not on a command line" not_logged 'proxy.stub.invalid'
argocd '{"repo": {"env": ['"$proxy"']}}'
STUB_ARGOCD_CHANGED=true WAIT_STEP_SECONDS=0 REPO_SERVER_WAIT_SECONDS=20 expect 0 "bootstrap: somebody changes Argo CD's object in the same moment" "$filled" demo.bootstrap
check "nobody's setting was lost" repo_server_env "HTTPS_PROXY=http://proxy.stub.invalid ARGOCD_EXEC_TIMEOUT=3m $off"
argocd '{}'
STUB_GITOPS_LATE=true WAIT_STEP_SECONDS=0 REPO_SERVER_WAIT_SECONDS=20 expect 0 "bootstrap: the Operator passes the setting on a little later" "$filled" demo.bootstrap
check "bootstrap looked again" test "$(grep -c '^oc set env' "$STUB_LOG")" -eq 2
STUB_GITOPS_IGNORES=true expect 1 "bootstrap: the setting never reaches the repo server" "$filled" demo.bootstrap
check "the root Application was not applied" not_logged 'root-application.yaml'
STUB_ROLLOUT_HANGS=true expect 1 "bootstrap: the repo server does not come back with it" "$filled" demo.bootstrap
check "the root Application was not applied" not_logged 'root-application.yaml'
rm "$work/.gitmodules"
GITOPS_REPO_SECRET_ID=stub/repository expect 0 "bootstrap: a private repository" "$filled" demo.bootstrap
# shellcheck disable=SC2317,SC2329
piped_secret() { jq -e --argjson keys "$1" '.metadata.labels["argocd.argoproj.io/secret-type"] == "repository" and (has("stringData") | not) and (.data | map_values(@base64d)) == ({type: "git"} + $keys)' "$STUB_STDIN.apply" >/dev/null; }
check "the credential reached oc through the pipe, as a repository secret" \
  piped_secret '{"url":"https://git.stub.invalid/group/project.git","username":"reader","password":"stub-repository-token"}'
check "the Secret was made whole, not merged" logged '^oc create -f - '
export STUB_REPOSITORY_STORED=true
GITOPS_REPO_SECRET_ID=stub/repository expect 0 "bootstrap: a private repository, once more" "$filled" demo.bootstrap
check "the old Secret was replaced whole, so nothing of it can stay" logged '^oc replace -f - '
check "only the Secret that bootstrap has looked at may be replaced" jq -e '.metadata.resourceVersion == "4711"' "$STUB_STDIN.apply"
STUB_REPOSITORY_CHANGED=true GITOPS_REPO_SECRET_ID=stub/repository expect 1 "bootstrap: somebody changes the credential at the same time" "$filled" demo.bootstrap
STUB_REPOSITORY_SECRET='{"url":"https://git.stub.invalid/group/another.git","username":"reader","password":"stub-other-token"}' \
  GITOPS_REPO_SECRET_ID=stub/repository expect 1 "bootstrap: a credential for another repository" "$filled" demo.bootstrap
check "Argo CD keeps the one that works" not_logged '^oc delete'
check "nothing of the other one reached the cluster" test ! -s "$STUB_STDIN.apply"
check "the log says which address it must have" grep -q 'the same address as repoURL in ' "$work/out.txt"
STUB_REPOSITORY_SECRET='{"url":"https://GIT.stub.invalid/group/project/","username":"reader","password":"stub-repository-token"}' \
  GITOPS_REPO_SECRET_ID=stub/repository expect 0 "bootstrap: the same repository, written a little differently" "$filled" demo.bootstrap
GITOPS_REPO_SECRET_ID=stub/repository expect 0 "bootstrap: and once more with the first form" "$filled" demo.bootstrap
check "the credential is the new one" piped_secret '{"url":"https://git.stub.invalid/group/project.git","username":"reader","password":"stub-repository-token"}'
expect 1 "bootstrap: the secret's name got lost" "$filled" demo.bootstrap
check "Argo CD keeps its credential" not_logged '^oc delete'
GITOPS_REPO_SECRET_ID=none expect 0 "bootstrap: the repository is public now" "$filled" demo.bootstrap
check "the old credential left the cluster" logged '^oc delete secret/cluster-config-repository '
STUB_REPOSITORY_STORED=odd GITOPS_REPO_SECRET_ID=none expect 1 "bootstrap: the cluster names another Secret than the one asked for" "$filled" demo.bootstrap
check "no Secret was removed" not_logged '^oc delete'
unset STUB_REPOSITORY_STORED
expect 0 "bootstrap: public from the first day" "$filled" demo.bootstrap
check "nothing was removed" not_logged '^oc delete'
GITOPS_REPO_SECRET_ID=none expect 0 "bootstrap: public from the first day, and the pipeline says so" "$filled" demo.bootstrap
check "nobody asked AWS for a secret with the name none" not_logged '^aws secretsmanager .*--secret-id none '
STUB_APPLY_REFUSES=true GITOPS_REPO_SECRET_ID=stub/repository expect 1 "bootstrap: the cluster refuses the Secret and quotes it" "$filled" demo.bootstrap
check "no word of the credential is in the log" test "$(grep -c stub-repository-token "$work/out.txt")" -eq 0
app='{"url":"https://git.stub.invalid/group/project.git","githubAppID":11,"githubAppInstallationID":"22","githubAppPrivateKey":"stub-app-key"}'
STUB_REPOSITORY_SECRET="$app" GITOPS_REPO_SECRET_ID=stub/repository expect 0 "bootstrap: a private repository with a GitHub App" "$filled" demo.bootstrap
check "the App's three keys arrived as text, and nothing else" \
  piped_secret '{"url":"https://git.stub.invalid/group/project.git","githubAppID":"11","githubAppInstallationID":"22","githubAppPrivateKey":"stub-app-key"}'
repository_address ssh://git.stub.invalid/group/project.git
STUB_REPOSITORY_SECRET='{"url":"ssh://git.stub.invalid/group/project.git","sshPrivateKey":"stub-ssh-key","note":"ours"}' \
  GITOPS_REPO_SECRET_ID=stub/repository expect 0 "bootstrap: a private repository with a deploy key" "$filled" demo.bootstrap
check "the key arrived, and a note of our own did not" piped_secret '{"url":"ssh://git.stub.invalid/group/project.git","sshPrivateKey":"stub-ssh-key"}'
repository_address https://git.stub.invalid/group/project.git
refused() { # refused <what> <the secret>
  STUB_REPOSITORY_SECRET="$2" GITOPS_REPO_SECRET_ID=stub/repository expect 1 "bootstrap: the repository secret $1" "$filled" demo.bootstrap
  check "the root Application was not applied" not_logged 'root-application.yaml'
}
refused "holds no way in" '{"url":"https://git.stub.invalid/group/project.git"}'
refused "holds an empty password" '{"url":"https://git.stub.invalid/group/project.git","username":"reader","password":""}'
refused "holds a password without a user name" '{"url":"https://git.stub.invalid/group/project.git","password":"stub-repository-token"}'
refused "holds half of a GitHub App" "$(jq -c 'del(.githubAppInstallationID)' <<<"$app")"
refused "holds an SSH key and a piece of a GitHub App" '{"url":"https://git.stub.invalid/group/project.git","sshPrivateKey":"stub-ssh-key","githubAppID":"11"}'
refused "holds a list where the password belongs" '{"url":"https://git.stub.invalid/group/project.git","username":"reader","password":["stub"]}'
refused "is no JSON" 'stub-repository-token'
check "the log does not repeat it" test "$(grep -c stub-repository-token "$work/out.txt")" -eq 0
refused "holds two ways in, and Argo CD would take the password" "$(jq -c '. + {username: "reader", password: "old"}' <<<"$app")"
printf 'stub authority\n' >"$work/bootstrap/git-server-ca.pem"
expect 0 "bootstrap: the Git server's certificate comes from an authority of its own" "$filled" demo.bootstrap
# shellcheck disable=SC2317,SC2329
known_authority() { jq -e '.data == {"git.stub.invalid": "stub authority\n"}' "$STUB_STDIN.authority" >/dev/null; }
check "Argo CD got the authority under the server's name" known_authority
check "before the root Application" test "$(grep -n 'argocd-tls-certs-cm' "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n 'root-application.yaml' "$STUB_LOG" | head -n 1 | cut -d: -f1)"
repository_address ssh://git.stub.invalid/group/project.git
expect 1 "bootstrap: a file with the authority, and an SSH address" "$filled" demo.bootstrap
check "the root Application was not applied" not_logged 'root-application.yaml'
repository_address https://git.stub.invalid/group/project.git
rm "$work/bootstrap/git-server-ca.pem"
STUB_OPERATORS_LATE=true expect 1 "bootstrap: an operator still rolls out when the wait is over" "$filled" demo.bootstrap
check "its name and its own words were shown" grep -qx 'Last answer: monitoring is not settled: Available is False, Rolling out the stack.' "$work/out.txt"
STUB_OPERATORS_LATE=true OPERATORS_WAIT_SECONDS=60 expect 0 "bootstrap: it waits for an operator that still rolls out" "$filled" demo.bootstrap
printf '{"items":[]}\n' >"$STUB_OPERATORS_JSON"
expect 1 "bootstrap: the cluster lists no operator" "$filled" demo.bootstrap
printf '{"items":[{"metadata":{"name":"dns"},"status":{}}]}\n' >"$STUB_OPERATORS_JSON"
expect 1 "bootstrap: an operator that says nothing yet" "$filled" demo.bootstrap
check "it says what is missing" grep -q 'dns is not settled: Available is not reported, no message; Degraded is not reported, no message' "$work/out.txt"
operators False
GITHUB_ACTIONS=true expect 0 "bootstrap on GitHub Actions" "$filled" demo.bootstrap github
check "the administrator's password was registered for masking" grep -q '^::add-mask::stub-admin-password$' "$work/out.txt"

# A cluster whose file sets sign_in. It has no password: the job's own token, and once a certificate that ends.
job_name='https://gitlab.stub.invalid#project_path:group/project:ref_type:branch:ref:main:ref_protected:true'
cluster_secret() { jq -cn --arg user "$job_name" --arg file "$1" '{api_url: "https://api.stub.invalid:443", pipeline_user: $user, first_kubeconfig: $file}'; }
STUB_CLUSTER_SECRET="$(cluster_secret stub-first-administrator)"
export STUB_CLUSTER_SECRET STUB_KNOWN_AS="$job_name"
# The real jq, but its command line is kept: every process on the runner could read a token there.
real_jq="$(type -P jq)"
# shellcheck disable=SC2016  # the stand-in expands them, not this script
printf '#!/usr/bin/env bash\nprintf "jq %%s\\n" "$*" >>"$STUB_STDIN.jq"\nexec "%s" "$@"\n' "$real_jq" >"$work/stubs/jq"
chmod +x "$work/stubs/jq"
# shellcheck disable=SC2317,SC2329
in_gitlab_job() { env GITLAB_CLUSTER_TOKEN=stub-id-token "$filled" "$1" gitlab main https://gitlab.stub.invalid/group/project; }
# shellcheck disable=SC2317,SC2329
nothing_left() { # no file of a sign-in on the runner, no token in a later command's environment, neither secret in a log or on a command line
  local place
  while IFS= read -r place; do [[ ! -e "$place" ]] || return 1; done <"$STUB_STDIN.places"
  not_logged '^left: ' && not_printed 'stub-first-administrator' && ! grep -q 'stub-id-token\|stub-first-administrator' "$STUB_LOG" "$STUB_STDIN.jq"
}
expect 1 "sign-in by token: not from a terminal" "$filled" demo.bootstrap
check "the reason was shown" grep -q 'accepts the ID token of its pipeline' "$work/out.txt"
expect 1 "sign-in by token: a GitLab job that asked for no token" "$filled" demo.bootstrap gitlab main https://gitlab.stub.invalid/group/project
check "the reason was shown" grep -q 'accepts the ID token of its pipeline' "$work/out.txt"
GITLAB_CLUSTER_TOKEN=stub-id-token expect 1 "sign-in by token: a GitHub job that may ask for no token" "$filled" demo.bootstrap github
check "the cluster was not asked" not_logged '^oc '
STUB_API_OUT_OF_REACH=true expect 1 "sign-in by token: the runner cannot reach the cluster's API" in_gitlab_job demo.bootstrap
check "no sign-in was tried" not_logged '^oc '
STUB_RIGHT_UNKNOWN=true expect 1 "sign-in by token: the cluster does not say whether this job has a right" in_gitlab_job demo.bootstrap
check "no answer did not bring in the temporary administrator" not_logged '^oc --kubeconfig'
STUB_CLUSTER_SECRET="$(cluster_secret '')" expect 1 "sign-in by token: AWS holds an empty certificate" in_gitlab_job demo.bootstrap
check "the way out was shown" grep -q 'plan and apply once more' "$work/out.txt"
STUB_NO_REASON=" - stub reason" expect 1 "sign-in by token: the cluster gives a reason with its no" in_gitlab_job demo.verify
check "that is a no" grep -q 'run bootstrap first' "$work/out.txt"
expect 1 "sign-in by token: verify before the first bootstrap" in_gitlab_job demo.verify
check "the reason was shown" grep -q 'run bootstrap first' "$work/out.txt"
check "the temporary administrator was not used" not_logged '^oc --kubeconfig'
STUB_KNOWN_AS=somebody expect 1 "sign-in by token: the cluster gives the job another name" in_gitlab_job demo.bootstrap
check "that name was shown" grep -q 'the cluster calls this job somebody' "$work/out.txt"
check "nobody got a right" not_logged '^oc --kubeconfig'
STUB_KNOWN_AS="${job_name/ref:main/ref:other}" expect 1 "sign-in by token: a job of another branch" in_gitlab_job demo.bootstrap
check "nobody got a right" not_logged '^oc --kubeconfig'
STUB_LOGIN_REFUSES=true expect 1 "sign-in by token: the cluster refuses the token" in_gitlab_job demo.bootstrap
STUB_FIRST_ENDED=true expect 1 "sign-in by token: the certificate has ended" in_gitlab_job demo.bootstrap
check "the way out was shown" grep -q 'raise first_admin' "$work/out.txt"
check "nothing of a sign-in was left behind" nothing_left
STUB_RIGHT_LOST=true expect 1 "sign-in by token: the right was given and does not arrive" in_gitlab_job demo.bootstrap
check "nothing else was applied" not_logged '^oc apply'
expect 0 "sign-in by token: the first bootstrap" in_gitlab_job demo.bootstrap
check "nothing of a sign-in was left behind" nothing_left
check "the job's token went into a file" grep -q '"token": "stub-id-token"' "$STUB_STDIN.job"
check "that file trusts the cluster's certificate only if the runner does" jq -e '.clusters == [{name: "cluster", cluster: {server: "https://api.stub.invalid:443"}}]' "$STUB_STDIN.job"
check "the certificate's file is the one from AWS" grep -qx 'stub-first-administrator' "$STUB_STDIN.first"
# shellcheck disable=SC2317,SC2329
right_for_job() { jq -e --arg user "$job_name" '.roleRef.name == "cluster-admin" and (.subjects | length) == 1 and .subjects[0].kind == "User" and .subjects[0].name == $user' "$STUB_STDIN.right" >/dev/null; }
check "exactly this job's name got the right" right_for_job
check "no password was asked for and no session was closed" not_logged '^oc log'
expect 0 "sign-in by token: the next bootstrap" in_gitlab_job demo.bootstrap
check "the temporary administrator was not used again" not_logged '^oc --kubeconfig'
expect 0 "sign-in by token: verify" in_gitlab_job demo.verify
check "verify gave no right" not_logged '^oc --kubeconfig\|^oc apply'
jq -c '.items += [{metadata: {name: "console"}, status: {conditions: [{type: "Degraded", status: "True", message: "no client"}]}}]' "$STUB_OPERATORS_JSON" >"$work/with" && mv "$work/with" "$STUB_OPERATORS_JSON"
expect 1 "sign-in by token: verify, and the web console never started" in_gitlab_job demo.verify
check "its own words were shown" grep -q 'console is not settled: Available is not reported, no message; Degraded is True, no client' "$work/out.txt"
operators False
rm -f "$STUB_STDIN.given"
STUB_KNOWN_AS="${job_name#*#}" expect 0 "sign-in by token: the cluster names the job without its issuer" in_gitlab_job demo.bootstrap
# shellcheck disable=SC2016  # jq expands it, not the shell
check "that name got the right" jq -e --arg user "${job_name#*#}" '.subjects == [{apiGroup: "rbac.authorization.k8s.io", kind: "User", name: $user}]' "$STUB_STDIN.right"
check "no program inherited the token" test ! -e "$STUB_STDIN.token-in-environment"
# shellcheck disable=SC2317,SC2329
sign_in_files_gone() { [[ -s "$STUB_STDIN.files" ]] && while read -r file; do [[ ! -e "$file" ]] || return 1; done <"$STUB_STDIN.files"; }
check "no sign-in file stayed on the runner" sign_in_files_gone
# The same on GitHub, whose token ends after five minutes: oc asks for one at each call, and no file holds any.
rm -f "$STUB_STDIN.given" "$STUB_STDIN.places" "$STUB_STDIN.files" "$STUB_STDIN.job" "$STUB_STDIN.right"
job_name='https://token.actions.githubusercontent.com#repo:group/project:ref:refs/heads/main:workflow_ref:group/project/.github/workflows/apply.yml@refs/heads/main'
STUB_CLUSTER_SECRET="$(cluster_secret stub-first-administrator)"
STUB_KNOWN_AS="$job_name"
# shellcheck disable=SC2317,SC2329
in_github_job() { env ACTIONS_ID_TOKEN_REQUEST_URL='https://actions.stub.invalid/token?api-version=2.0' ACTIONS_ID_TOKEN_REQUEST_TOKEN=stub-request-token "$filled" "$1" github; }
STUB_GITHUB_REFUSES=true expect 1 "sign-in by token on GitHub: GitHub gives no token" in_github_job demo.bootstrap
check "nobody got a right" not_logged '^oc --kubeconfig'
STUB_KNOWN_AS="${job_name/apply.yml/plan.yml}" expect 1 "sign-in by token on GitHub: another workflow" in_github_job demo.bootstrap
check "nobody got a right" not_logged '^oc --kubeconfig'
rm -f "$STUB_STDIN.tokens"
expect 0 "sign-in by token on GitHub: the first bootstrap" in_github_job demo.bootstrap
check "exactly this job's name got the right" right_for_job
# shellcheck disable=SC2317,SC2329
fresh_each_time() { [[ "$(wc -l <"$STUB_STDIN.tokens")" -gt 5 && "$(wc -l <"$STUB_STDIN.tokens")" -eq "$(grep '^oc ' "$STUB_LOG" | grep -vc '^oc --kubeconfig')" ]]; }
check "each call of oc got a token of its own" fresh_each_time
# shellcheck disable=SC2016  # jq expands it, not the shell
check "the sign-in file holds no token" jq -e --arg root "$(cd "$(dirname "$filled")/.." && pwd)" '.users == [{name: "job", user: {exec:
  {apiVersion: "client.authentication.k8s.io/v1", interactiveMode: "Never", command: ($root + "/scripts/github-cluster-token.sh"), args: ["demo"]}}}]' "$STUB_STDIN.job"
check "nothing of a sign-in was left behind" nothing_left
# shellcheck disable=SC2016  # the inner bash expands them
check "what allows the job to ask was on no command line" bash -c '! grep -q stub-request-token "$1" "$2"' bash "$STUB_LOG" "$STUB_STDIN.jq"
expect 0 "sign-in by token on GitHub: verify" in_github_job demo.verify
check "verify gave no right" not_logged '^oc --kubeconfig\|^oc apply'
check "no sign-in file stayed on the runner" sign_in_files_gone
# shellcheck disable=SC2016  # GitLab's own form, not the shell's
check "both jobs ask for a token of this one cluster" test "$(grep -cF 'aud: urn:rosa-cluster:$[[ inputs.cluster ]]' ci/lifecycle.gitlab-ci.yml)" = 2
rm "$work/stubs/jq"
unset STUB_CLUSTER_SECRET STUB_KNOWN_AS

# The two jobs that sign in to a cluster, and no other, ask for its token, and Terraform names the same audience.
# shellcheck disable=SC2317,SC2329,SC2016  # Terraform's own dollar sign
cluster_token_jobs() {
  awk '/^[a-z.][a-z_-]*:/ { job = $1 } /^ *aud: urn:rosa/ { sub(/^ *aud: /, ""); print job $0 }' ci/lifecycle.gitlab-ci.yml |
    diff - <(printf '%s:urn:rosa-cluster:$[[ inputs.cluster ]]\n' bootstrap verify) &&
    grep -qF '"urn:rosa-cluster:${var.cluster_name}"' terraform/cluster/access.tf
}
check "bootstrap and verify alone ask for the cluster's token, by the name that Terraform gives it" cluster_token_jobs
# GitLab ends an ID token with the job's time limit, and after five minutes when the job has none.
# shellcheck disable=SC2317,SC2329
token_outlasts_the_waits() {
  local limit
  limit="$(job_timeout_minutes ci/lifecycle.gitlab-ci.yml 1 bootstrap timeout)" && ((limit >= 95)) &&
    job_timeout_minutes ci/lifecycle.gitlab-ci.yml 1 verify timeout >/dev/null
}
check "both jobs have a time limit, and bootstrap's is longer than its waits" token_outlasts_the_waits
# shellcheck disable=SC2016  # the single quotes are the point: nothing here may expand
API_WAIT_SECONDS='a[$(touch planted)]' expect 1 "bootstrap: a wait limit that hides a command" "$filled" demo.bootstrap
check "nothing was planted" test ! -e planted
mkdir -p "$work/clusters/other" && cp clusters/demo/cluster.tfvars "$work/clusters/other/"
expect 1 "any target: the folder's name and the name inside its file differ" "$filled" other.verify
check "the reason was shown" grep -q 'must set cluster_name to "other"' "$work/out.txt"

expect 0 "verify: everything as asked" scripts/run.sh demo.verify
check "verify changed nothing: no apply and no Red Hat credential" not_logged '^oc apply\|stub/red-hat'
check "it verified the cluster without a word of an upgrade" grep -qx 'Verified demo. Nothing was changed.' "$work/out.txt"
STUB_OPERATORS_PARTIAL_FIRST=true WAIT_STEP_SECONDS=0 expect 0 "verify: a timed-out partial answer is discarded before the retry" scripts/run.sh demo.verify
check "both operator reads ran" test "$(grep -c '^oc get clusteroperators' "$STUB_LOG")" -eq 2
outputs installing 4.22.9
expect 1 "verify: Red Hat does not report ready" scripts/run.sh demo.verify
# The cluster runs 4.22.9 in these cases. The copy asks for the version that each case needs.
asks_for() { sed -i.bak "s|^openshift_version .*|openshift_version = \"$1\"|" "$work/clusters/demo/cluster.tfvars"; }
outputs ready 4.22.8 && asks_for 4.22.8
expect 1 "verify: the cluster runs neither the version in Git nor the recorded one" "$filled" demo.verify
asks_for 4.22.9
expect 0 "verify: after an upgrade the state still has the old version" "$filled" demo.verify
check "it says what brings the state up to date" grep -q 'The upgrade has ended. The next apply' "$work/out.txt"
for quiet in STUB_UPGRADE_RUNS STUB_NO_HISTORY; do
  export "$quiet=true"
  expect 0 "verify: the wanted version stands there, and the cluster does not call it complete ($quiet)" "$filled" demo.verify
  check "it does not say that the upgrade has ended" not_printed 'The upgrade has ended'
  check "it repeats the cluster's own words" grep -q "It says: $([[ "$quiet" == STUB_NO_HISTORY ]] && echo nothing || echo 'Unable to apply 4.22.9: the cluster operator console is not available')\$" "$work/out.txt"
  check "it says so, also in its last line" grep -qx 'Verified demo, but its version is not complete yet. Nothing was changed.' "$work/out.txt"
  unset "$quiet"
done
outputs ready 4.22.9 && asks_for 4.23.1
expect 0 "verify: during an upgrade the cluster still runs the old version" "$filled" demo.verify
check "it says that the upgrade is not over" grep -q 'An upgrade still runs, or its apply' "$work/out.txt"
asks_for 4.22.9
expect 0 "verify: the version in Git, in the state and in the cluster" "$filled" demo.verify
check "and says nothing of an upgrade" not_printed 'pgrade'
outputs ready 4.22.9 && nodes True False
expect 1 "verify: a worker is not Ready" scripts/run.sh demo.verify
check "the other checks ran all the same" grep -q '1 of the checks above failed' "$work/out.txt"
outputs ready 4.22.9 4 && nodes True True True
expect 1 "verify: a worker that Terraform asked for has no machine" scripts/run.sh demo.verify
check "it shows both numbers" grep -qx 'WRONG there are at least 4 worker nodes and every one is Ready (3 found)' "$work/out.txt"
nodes True True True True
STUB_WORKER_LATE=true WORKERS_WAIT_SECONDS=60 WAIT_STEP_SECONDS=0 expect 0 "verify: it waits for a new worker's machine" scripts/run.sh demo.verify
for closed in '{"spec":{"unschedulable":true}}' '{"metadata":{"deletionTimestamp":"2025-12-26T05:30:00Z"}}'; do
  nodes True True True True && with_node "$closed"
  expect 1 "verify: a worker that is on its way out does not count ($closed)" scripts/run.sh demo.verify
  check "it shows the number without it" grep -qx 'WRONG there are at least 4 worker nodes and every one is Ready (3 found)' "$work/out.txt"
  check "and its name" grep -qx '      Not counted, because they take no new pods: node-4' "$work/out.txt"
  nodes True True True True False && with_node "$closed"
  expect 0 "verify: the old worker of an upgrade may be down ($closed)" scripts/run.sh demo.verify
done
outputs ready 4.22.9 null && nodes True
expect 0 "verify: a state from before the number of workers was in it" scripts/run.sh demo.verify
check "it says that it does not know the number" grep -q "Terraform's state does not say how many workers Git asks for" "$work/out.txt"
outputs ready 4.22.9 '"four"' && nodes True
expect 1 "verify: the number of workers is no number" scripts/run.sh demo.verify
check "it says so" grep -q "Terraform's output workers is not a number: four" "$work/out.txt"
outputs ready 4.22.9 && nodes True True && operators True
expect 1 "verify: a cluster operator is Degraded" scripts/run.sh demo.verify
check "its name was shown" grep -qx 'monitoring is not settled: Degraded is True, no message' "$work/out.txt"
operators Unknown
expect 1 "verify: an operator does not know whether it is Degraded" scripts/run.sh demo.verify
check "that was shown" grep -qx 'monitoring is not settled: Degraded is Unknown, no message' "$work/out.txt"
printf '{"items":[{"metadata":{"name":"monitoring"},"status":{"conditions":[{"type":"Available","status":"True"}]}}]}\n' >"$STUB_OPERATORS_JSON"
expect 1 "verify: an operator says nothing about Degraded" scripts/run.sh demo.verify
operators False
STUB_OPERATORS_LATE=true OPERATORS_WAIT_SECONDS=60 expect 1 "verify: it judges at the first look and does not wait" scripts/run.sh demo.verify
operators False && application Synced Healthy Failed
expect 1 "verify: Synced and Healthy, and the last operation Failed" scripts/run.sh demo.verify
check "all checks ran and one summary named the count" grep -q '1 of the checks above failed' "$work/out.txt"
check "it says what to do after a revert" grep -q 'run bootstrap again: it starts the sync that is missing' "$work/out.txt"
change '.status.sync.revision = "stubrefused"'
expect 1 "verify: the last sync of the commit that stands has failed" scripts/run.sh demo.verify
check "it does not send anybody to bootstrap" not_printed 'run bootstrap again'
application Synced Healthy Running
expect 1 "verify: the last sync still runs" scripts/run.sh demo.verify
check "it says so, with Argo CD's own words" grep -q 'A sync still runs.*It says: stub message' "$work/out.txt"
application Unknown Healthy Succeeded
expect 1 "verify: Argo CD cannot read Git" scripts/run.sh demo.verify
check "it says so, with Argo CD's own words" grep -q 'cannot compare the cluster with Git.*stub reason' "$work/out.txt"
application OutOfSync Degraded Succeeded
STUB_GITOPS_PHASE=Pending expect 1 "verify: several problems at once" scripts/run.sh demo.verify
check "both problems were counted" grep -q '2 of the checks above failed' "$work/out.txt"
application Synced Healthy Succeeded

GITHUB_ACTIONS=true GH_TOKEN=stub-job-token STUB_PLAN_JSON=tests/plan-gate/pass-create.json expect 0 "plan on GitHub Actions" on_github scripts/run.sh demo.plan
check "the secret was registered for masking" grep -q '^::add-mask::stub-secret-value$' "$work/out.txt"

# Exercise the actual Docker entrypoint scalar, including before Bash starts.
gitlab_entrypoint="$(sed -n '/^      - |$/,/^      - --$/{ /^        /s/^        //p; }' ci/lifecycle.gitlab-ci.yml)"
# shellcheck disable=SC2016  # Check PATH in the child launched by the entrypoint.
expect 0 "GitLab entrypoint: clean settings reach the runner shell" \
  env -i /bin/sh -c "$gitlab_entrypoint" -- /bin/sh -c 'test "$PATH" = /usr/local/bin:/usr/bin:/bin'
for setting in BASH_ENV ENV SHELLOPTS BASHOPTS PS4; do
  expect 1 "GitLab entrypoint: refuses $setting before launching the runner shell" \
    env -i "$setting=" /bin/sh -c "$gitlab_entrypoint" -- /bin/sh -c 'exit 0'
  check "the entrypoint names $setting" grep -q "^Stopped: $setting .*before the runner shell" "$work/out.txt"
done

# The runner sources the guard before starting any other job command.
# shellcheck disable=SC2016,SC2317,SC2329
gitlab_guard() {
  env -i PATH=/unused CI_PROJECT_URL=https://gitlab.example.com/group/project \
    CI_DEFAULT_BRANCH=release/default CI_COMMIT_BRANCH=release/default \
    CI_COMMIT_REF_PROTECTED=true CI_PIPELINE_SOURCE=web "$@" /bin/bash -c '
      # GitLab Runner changes into the project folder before the first job line, and Bash then exports OLDPWD.
      cd "$PWD" &&
      source scripts/gitlab-guard.sh demo release/default https://gitlab.example.com/group/project &&
      [[ $PATH == /usr/local/bin:/usr/bin:/bin ]]
    '
}
expect 0 "GitLab guard: known protected branch and project with a fixed PATH" gitlab_guard
expect 0 "GitLab guard: an authenticated API pipeline" gitlab_guard CI_PIPELINE_SOURCE=api
expect 0 "GitLab guard: a protected API job with the native runner exports" gitlab_guard \
  CI_PIPELINE_SOURCE=api CI=true CI_SERVER=yes CI_JOB_TOKEN=stub GITLAB_OIDC_TOKEN=stub FF_USE_FASTZIP=true \
  RUNNER_TEMP_PROJECT_DIR=/builds/group/project.tmp RUNNER_ALLOW_HTTP2=false \
  HOME=/unused HOSTNAME=runner PWD="$PWD" SHLVL=0 LANG=C LC_ALL=C
expect 0 "GitLab guard: the variable that Podman sets in every container" gitlab_guard CI_PIPELINE_SOURCE=api container=podman
for source in push trigger schedule parent_pipeline pipeline merge_request_event; do
  expect 1 "GitLab guard: refuses pipeline source $source" gitlab_guard "CI_PIPELINE_SOURCE=$source"
done
expect 1 "GitLab guard: API start on an unprotected ref" gitlab_guard CI_PIPELINE_SOURCE=api CI_COMMIT_REF_PROTECTED=false
for setting in CLUSTER BASH_ENV AWS_ENDPOINT_URL_STS TF_CLI_ARGS_plan TF_CLI_CONFIG_FILE TF_VAR_region \
  RED_HAT_PLAN_SECRET_ID HTTPS_PROXY KUBECONFIG IMAGE_CUSTOM_SETTING UNREVIEWED_INPUT RUNNER_UNREVIEWED_SETTING; do
  expect 1 "GitLab guard: $setting is refused by name before sign-in" gitlab_guard "$setting="
  check "the refusal names $setting" grep -q "Stopped: $setting " "$work/out.txt"
done
expect 1 "GitLab guard: inherited default branch differs" gitlab_guard CI_DEFAULT_BRANCH=unreviewed
expect 1 "GitLab guard: inherited project URL differs" gitlab_guard CI_PROJECT_URL=https://wrong.invalid/group/project

# This stand-in differs from the real jq in one point, like jq 1.6: no answer at all is a success.
mkdir "$work/old" && printf '#!/usr/bin/env bash\n[[ "$*" == "-e ." ]] || exec %q "$@"\n' "$(type -P jq)" >"$work/old/jq" && chmod +x "$work/old/jq" || exit 1
PATH="$work/old:$PATH" expect 2 "plan: a jq that is too old" make --no-print-directory cluster.demo.plan
check "it names the version that is needed" grep -q 'jq 1.7 or newer' "$work/out.txt"
check "AWS was not called" not_logged '^aws'
# Check the outer target too. A failing Terraform stand-in prevents a recursive make check if its early check is lost.
for tool in terraform shellcheck tflint checkov gitleaks actionlint; do
  printf '#!/bin/sh\nexit 91\n' >"$work/old/$tool" && chmod +x "$work/old/$tool" || exit 1
done
PATH="$work/old:$PATH" expect 2 "make check: a jq that is too old" make --no-print-directory check
check "make check names the jq version before trying Terraform" grep -q 'jq 1.7 or newer' "$work/out.txt"

# The GitLab sign-in is sourced by a job. Each case runs it in a fresh shell, as a job would.
# shellcheck disable=SC2317,SC2329
sign_in() { bash -c 'source scripts/gitlab-sign-in.sh "$1" 3600 && test "$AWS_ACCESS_KEY_ID" = STUBKEYID -a -n "$AWS_SESSION_TOKEN" -a -z "${GITLAB_OIDC_TOKEN:-}"' bash "$1"; }
export CI_PROJECT_ID=7 CI_JOB_ID=42 AWS_REGION=stub-region
GITLAB_OIDC_TOKEN=stub-id-token ROLE_ARN=ignored SESSION_SECONDS=1 expect 0 "GitLab sign-in: a session is set and the token is dropped" sign_in stub/role/plan
check "the exchange used only the literal role and duration" grep -q -- '--role-arn stub/role/plan --role-session-name gitlab-7-42 .*--duration-seconds 3600' "$STUB_LOG"
check "the token reached the AWS CLI through a file, not on the command line" grep -qx 'stub-id-token' "$STUB_STDIN.token"
# shellcheck disable=SC2016  # the single quotes are the point: nothing here may expand
check "the token's file was removed" sh -c '! ls "$(sed -n "s|.*--web-identity-token file://\([^ ]*\).*|\1|p" "$STUB_LOG")" 2>/dev/null'
expect 1 "GitLab sign-in: no ID token" sign_in stub/role/plan
check "AWS was not called" test ! -s "$STUB_LOG"
GITLAB_OIDC_TOKEN=stub-id-token expect 1 "GitLab sign-in: no role" sign_in ""
STUB_STS_REFUSES=true GITLAB_OIDC_TOKEN=stub-id-token expect 1 "GitLab sign-in: AWS refuses the token" sign_in stub/role/plan
for session in '' 'STUBKEYID stub-session-secret' 'None None None' $'key secret token\nkey2 secret2 token2'; do
  STUB_STS_ANSWER="$session" GITLAB_OIDC_TOKEN=stub-id-token expect 1 "GitLab sign-in: rejects an incomplete or ambiguous AWS session" sign_in stub/role/plan
  check "the sign-in proof line was not printed" not_printed '^Signed in to AWS'
done

exit "$failed"
