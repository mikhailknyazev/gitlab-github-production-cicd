#!/usr/bin/env bash
# Purpose: what every target shares: strict mode, checked inputs, the Red Hat sign-in and terraform init.
# Common failure: shell tracing (set -x) left on in a pipeline; one traced line can print a credential.
set +x
set -euo pipefail

die() {
  printf 'Stopped: %s\n' "$*" >&2
  exit 1
}

need() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed on this machine"
  done
  # For jq 1.6, no answer at all is a success, so a check that got none would pass (install-tools.sh).
  if [[ " $* " == *" jq "* ]] && jq -e . </dev/null >/dev/null 2>&1; then
    die "this machine has $(jq --version), and the scripts need jq 1.7 or newer (https://jqlang.org/download/)"
  fi
}

# require NAME "what it is": stop with a plain sentence when a setting is missing.
require() {
  [[ -n "${!1:-}" ]] || die "set $1 to $2"
}

# sha256sum on Linux, shasum on macOS.
sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER="${1:?Give a cluster name}"
forge="${2:-local}"
gitlab_branch="${3:-}"
gitlab_project_url="${4:-}"
case "$forge" in
  github | gitlab | local) ;;
  *) die "give github, gitlab or local as the forge" ;;
esac
role_set="${ROLE_SET_NAME:-cluster-lifecycle}"
[[ "$role_set" =~ ^[A-Za-z0-9][A-Za-z0-9_+=,.@-]{0,56}$ ]] || die "ROLE_SET_NAME is not a valid role prefix"
TF_DIR="$ROOT/terraform/cluster"
VAR_FILE="$ROOT/clusters/$CLUSTER/cluster.tfvars"
# What the plan target leaves for people to read: the gate's report and the plan's checksum.
# The plan file itself never stays on this machine.
# shellcheck disable=SC2034  # used by the target scripts that source this file
PLAN_DIR="${PLAN_DIR:-$ROOT/.plans/$CLUSTER}"

[[ -f "$VAR_FILE" ]] || die "clusters/$CLUSTER/cluster.tfvars does not exist"
# The folder's name chooses the state and the pipeline's rights. The name inside the file
# chooses what is built. They must be the same cluster.
grep -Eq "^cluster_name[[:space:]]*=[[:space:]]*\"$CLUSTER\"[[:space:]]*\$" "$VAR_FILE" ||
  die "clusters/$CLUSTER/cluster.tfvars must set cluster_name to \"$CLUSTER\""
require STATE_BUCKET "the S3 bucket that holds Terraform state"
require STATE_REGION "the region of that bucket"

export TF_IN_AUTOMATION=1
export TF_INPUT=0

tf() {
  terraform -chdir="$TF_DIR" "$@"
}

# One state object per cluster, locked in S3 itself. The lock file must already list
# this machine's platform; "readonly" makes a missing checksum an error, not a silent edit.
tf_init() {
  tf init -input=false -reconfigure -lockfile=readonly \
    -backend-config="bucket=$STATE_BUCKET" \
    -backend-config="region=$STATE_REGION" \
    -backend-config="key=clusters/$CLUSTER/terraform.tfstate" \
    -backend-config="use_lockfile=true"
}

# A saved plan holds secrets in clear text, so it is kept where the state is kept: in the state
# bucket, under IAM, and never in the forge. Its place carries its checksum, so the checksum
# that a person has read also names the one object that an apply may fetch.
plan_place() { # plan_place <checksum>
  printf 's3://%s/plans/%s/%s/%s' "$STATE_BUCKET" "$role_set" "$CLUSTER" "$1"
}

s3_copy() { # s3_copy <from> <to>
  aws s3 cp --only-show-errors --region "$STATE_REGION" "$1" "$2"
}

# Leave the executable search path available and discard the calling environment, including all
# Git repository and configuration overrides. Keep the checkout's own remote configuration.
read_git() {
  env -i PATH="$PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
    git -C "$ROOT" -c "safe.directory=$ROOT" "$@"
}

# Ask the reviewed HTTPS project outside the checkout. A clean shell reads the token from a pipe
# so an external env command never receives the token as a command-line assignment. The runner names a
# file with the authority of GitLab's certificate; without it, Git here knows only the public ones.
read_gitlab_remote() (
  set +x
  require CI_JOB_TOKEN "the GitLab job's own token for reading its project"
  local git_path recipient host project_path
  git_path="$(type -P git)" || die "git is not installed on this machine"
  recipient="${1#https://}"
  host="${recipient%%/*}"
  project_path="${recipient#*/}"
  # shellcheck disable=SC2016  # The clean child expands its own environment.
  printf '%s\n' "$CI_JOB_TOKEN" |
    env -i GITLAB_CREDENTIAL_HELPER="$ROOT/scripts/gitlab-credential.sh" \
      GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
      ${CI_SERVER_TLS_CA_FILE:+"GIT_SSL_CAINFO=$CI_SERVER_TLS_CA_FILE"} \
      /bin/bash -c '
        IFS= read -r CI_JOB_TOKEN && [[ -n "$CI_JOB_TOKEN" ]] || exit 1
        export CI_JOB_TOKEN
        exec "$@"
      ' bash "$git_path" -C / -c "safe.directory=$ROOT" -c credential.helper= -c credential.useHttpPath=true \
      -c "credential.https://${recipient}.username=gitlab-ci-token" \
      -c "credential.https://${recipient}.helper=!\"\$GITLAB_CREDENTIAL_HELPER\" $host $project_path" \
      -c http.followRedirects=false ls-remote -- "$1" "$2"
)

# The commit of this checkout. A plan is applied from the commit that it was made from.
# Only the checkout is asked: a variable typed into a form must not be able to name a commit.
source_commit() {
  local commit
  commit="$(read_git rev-parse HEAD 2>/dev/null)" || die "cannot tell which commit this checkout holds"
  [[ "$commit" =~ ^[0-9a-f]{40,64}$ ]] || die "the commit of this run is not a commit ID"
  printf '%s\n' "$commit"
}

# A plan is saved with its commit, and apply trusts that name. So nothing that goes into a plan may differ
# from the commit. In a pipeline this is always so; in a terminal a half-finished edit would slip in.
require_committed_files() { # require_committed_files <commit>
  local changed hidden marked outside
  changed="$(read_git status --porcelain --untracked-files=all -- terraform clusters scripts)" ||
    die "cannot tell whether this checkout holds changes of its own"
  [[ -z "$changed" ]] || die "these files are not as commit $1 has them; commit and merge them, or take them back:
$changed"
  # Terraform also reads a file that Git was told to ignore, such as override.tf or a second *.auto.tfvars, and
  # a file that Git was told to call unchanged. What "terraform init" fetches into .terraform is not counted.
  hidden="$(read_git ls-files --others --ignored --exclude-standard -- terraform clusters scripts)" ||
    die "cannot tell whether Git ignores a file that Terraform reads"
  hidden="$(grep -E '\.(tf|tofu|tfvars)(\.json)?$' <<<"$hidden" | grep -v '/\.terraform/' || true)"
  [[ -z "$hidden" ]] || die "Terraform would read these files, and Git ignores them, so commit $1 does not have them; move them away:
$hidden"
  marked="$(read_git ls-files -v -- terraform clusters scripts)" || die "cannot tell whether Git looks at every file"
  marked="$(sed -n 's/^[a-zS] //p' <<<"$marked")"
  [[ -z "$marked" ]] || die "Git was told not to look at these files; take it back with: git update-index --no-assume-unchanged --no-skip-worktree <file>
$marked"
  # Terraform takes values and options from its environment too, and no commit shows them.
  outside="$(compgen -e | grep -E '^TF_(VAR_|CLI_ARGS)' || true)"
  [[ -z "$outside" ]] || die "these variables would change the plan, and no commit shows them; unset them: ${outside//$'\n'/ }"
}

# Plan and apply run only on the newest commit of the branch the forge uses. A
# re-run or a retry of an old run would otherwise plan or apply an outdated commit and undo newer
# changes. The check never switches itself off: if it cannot ask, it stops.
# Destroy, bootstrap and verify do not ask: a destroy must work from any commit.
require_newest_commit() {
  local newest branch=main ref remote=origin
  if [[ "$forge" == github ]]; then
    # A GitHub job's checkout keeps no credential, so the job asks GitHub's API.
    need curl
    require GH_TOKEN "the job's own token, so that the job can ask GitHub for the newest commit"
    [[ "${GITHUB_REPOSITORY:-}" =~ ^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$ ]] || die "GitHub did not name the repository"
    # The token goes to the GitHub API over curl's standard input, never on a command line.
    newest="$(printf 'header = "Authorization: Bearer %s"\nheader = "Accept: application/vnd.github.sha"\n' "$GH_TOKEN" |
      curl -q -fsS --connect-timeout 10 --max-time 30 --config - "https://api.github.com/repos/$GITHUB_REPOSITORY/commits/heads/main")" ||
      die "could not ask GitHub for the newest commit of main"
  else
    need git
    if [[ "$forge" == gitlab ]]; then
      branch="$gitlab_branch"
      remote="$gitlab_project_url.git"
      [[ "$gitlab_project_url" =~ ^https://[a-zA-Z0-9.-]+(:[0-9]+)?(/[a-zA-Z0-9_.-]+){2,}$ ]] ||
        die "give the reviewed GitLab project's HTTPS URL"
    fi
    ref="refs/heads/$branch"
    if [[ -z "$branch" ]] || ! read_git check-ref-format "$ref"; then
      die "the default branch is not a valid Git ref"
    fi
    newest="$({
      if [[ "$forge" == gitlab ]]; then
        read_gitlab_remote "$remote" "$ref"
      else
        read_git ls-remote "$remote" "$ref"
      fi
    } | awk -v ref="$ref" '$2 == ref { print $1 }')" ||
      die "could not ask the remote for the newest commit of $branch"
  fi
  [[ "$newest" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || die "the remote did not report one commit for $branch"
  [[ "$newest" == "$(source_commit)" ]] ||
    die "this run holds a commit that is no longer the newest on $branch; start a new run"
}

# Plan uses the viewer account. Apply and destroy use the separate writer account.
# Each job reads its own secret after signing in to AWS.
red_hat_sign_in() {
  local secret setting="$1"
  if [[ "$forge" == local && -n "${RHCS_CLIENT_ID:-}" && -n "${RHCS_CLIENT_SECRET:-}" ]]; then
    return 0
  fi
  require "$setting" "the exact name of this job's Red Hat service-account secret"
  need aws jq
  secret="$(aws secretsmanager get-secret-value --secret-id "${!setting}" \
    --query SecretString --output text --no-cli-pager)" ||
    die "AWS gave no secret ${!setting}; at a terminal, export AWS_REGION with the region that holds it"
  RHCS_CLIENT_ID="$(printf '%s' "$secret" | jq -er .client_id)"
  RHCS_CLIENT_SECRET="$(printf '%s' "$secret" | jq -er .client_secret)"
  export RHCS_CLIENT_ID RHCS_CLIENT_SECRET
  # GitHub Actions hides a value in logs once it is registered. GitLab has no such call,
  # so the scripts never print it in the first place.
  if [[ "$forge" == github ]]; then
    printf '::add-mask::%s\n' "$RHCS_CLIENT_SECRET"
  fi
}

# An access token of the service account, for the few questions that Terraform does not ask Red Hat. Both secrets
# reach curl on standard input, so neither is ever part of a command line. -q leaves out a person's own .curlrc,
# which could print them.
red_hat_access() {
  jq -nr '"user = " + (env.RHCS_CLIENT_ID + ":" + env.RHCS_CLIENT_SECRET | tojson)' |
    curl -q --config - --fail --silent --show-error --max-time 30 --retry 3 \
      --data grant_type=client_credentials --data scope=openid \
      https://sso.redhat.com/auth/realms/redhat-external/protocol/openid-connect/token | jq -er .access_token
}

# clusters_at_red_hat <AWS account>: the clusters with this run's name there, each as "ID (state)". No line means none.
# The same name in another AWS account does not count.
clusters_at_red_hat() {
  local access
  access="$(red_hat_access)" || return
  printf 'header = "Authorization: Bearer %s"\n' "$access" |
    curl -q --config - --fail --silent --show-error --max-time 30 --retry 3 --get --data-urlencode "search=name = '$CLUSTER'" \
      https://api.openshift.com/api/clusters_mgmt/v1/clusters |
    jq -ser --arg account ":$1:" '
      if length != 1 or (.[0].items | type) != "array"
        or (.[0].total != (.[0].items | length))
        or (all(.[0].items[]; (.id | type == "string" and length > 0)) | not)
      then error("not the whole list") else .[0].items end
      | map(select((.aws.sts.role_arn // $account) | contains($account)) | "\(.id) (\(.state // "no state"))") | join(", ")'
}

# new_clusters <saved plan>: how many clusters this plan creates.
new_clusters() {
  tf show -json "$1" | jq '[.resource_changes[]
    | select(.type == "rhcs_cluster_rosa_hcp" and .mode != "data" and .change.actions == ["create"])] | length'
}

# no_second_cluster <saved plan> <kept or applied>: if the state is lost, Terraform plans a second cluster beside the one that
# runs, and nothing in this plan looks wrong. So Red Hat is asked for the name if the plan creates a cluster.
no_second_cluster() {
  local creates account listed
  creates="$(new_clusters "$1")"
  ((creates > 0)) || return 0
  if ! account="$(aws sts get-caller-identity --query Account --output text --no-cli-pager)" ||
    [[ ! "$account" =~ ^[0-9]{12}$ ]]; then
    die "AWS did not report the calling account; the new cluster plan was not $2"
  fi
  listed="$(clusters_at_red_hat "$account")" ||
    die "Red Hat did not say whether it has a cluster $CLUSTER already, so this plan for a new one was not $2; start the job again"
  [[ -z "$listed" ]] || die "Red Hat has a cluster $CLUSTER already, $listed, and this plan would build a second one, so it was not $2." \
    "If another run has just built that cluster, make a new plan. If the state is lost, see \"Backup and rebuild\" in" \
    "docs/operations/day2-and-production.md. If a create was cut off, see \"A create that was cut off\" in docs/operations/removing-a-cluster.md"
}

# wait_until <seconds> <what> <command...>: repeat one read until it succeeds or the time is used up.
# Only reads and repeatable steps go through here. When it gives up, it shows the last answer,
# because "no such host", "certificate" and "401" need three different fixes.
wait_until() {
  local limit="$1" what="$2" started=$SECONDS tries=0 last
  shift 2
  # The limit can come from a pipeline variable, and the shell would run a command hidden in it.
  [[ "$limit" =~ ^[0-9]+$ ]] || die "a wait limit must be a whole number of seconds"
  until last="$("$@" 2>&1)"; do
    tries=$((tries + 1))
    if ((SECONDS - started >= limit)); then
      printf 'Last answer: %s\n' "$(tail -n 1 <<<"$last")" >&2
      die "gave up after ${limit}s and $tries tries: $what"
    fi
    sleep "${WAIT_STEP_SECONDS:-15}"
  done
  echo "Ready after $((SECONDS - started))s: $what"
}

# Bootstrap and verify talk to the cluster itself. They sign in as the administrator that was made
# with the cluster. The apply target stored that sign-in in AWS Secrets Manager under an exact name.
# A cluster whose file sets sign_in has no such administrator; there the job uses its own ID token.
cluster_sign_in() {
  need aws jq oc curl
  local secret username password pipeline_user
  secret="$(aws secretsmanager get-secret-value --secret-id "rosa/$CLUSTER/admin" \
    --query SecretString --output text --no-cli-pager)" ||
    die "AWS gave no sign-in for $CLUSTER; at a terminal, export AWS_REGION with the cluster's region"
  CLUSTER_API_URL="$(printf '%s' "$secret" | jq -er .api_url)"
  pipeline_user="$(printf '%s' "$secret" | jq -r '.pipeline_user // ""')"
  if [[ -n "$pipeline_user" ]]; then
    own_token_sign_in "$pipeline_user" "$secret"
    return
  fi
  username="$(printf '%s' "$secret" | jq -er .username)"
  password="$(printf '%s' "$secret" | jq -er .password)"
  if [[ "$forge" == github ]]; then
    printf '::add-mask::%s\n' "$password"
  fi

  # A sign-in file of this job's own, never the one in a home folder. When the job ends, the
  # session is closed on the cluster and the file is removed.
  KUBECONFIG="$(mktemp)"
  export KUBECONFIG
  trap 'oc logout >/dev/null 2>&1 || true; rm -f "$KUBECONFIG"' EXIT

  reach_cluster
  # A new cluster can refuse its administrator for the first minutes, so this is repeated too.
  wait_until "${LOGIN_WAIT_SECONDS:-600}" "the cluster accepts the administrator's sign-in" \
    sign_in_once "$username" "$password"
}

# First the path, then the sign-in: two different failures with two different owners.
# Any HTTP answer counts here. The question is only whether the name resolves and TLS completes.
reach_cluster() {
  wait_until "${API_WAIT_SECONDS:-900}" "this runner reaches $CLUSTER_API_URL" \
    curl --silent --show-error --output /dev/null --connect-timeout 5 --max-time 10 "$CLUSTER_API_URL/version"
}

# The job's own ID token, made for this one cluster. It opens nothing until the first bootstrap has given
# its name the administrator's right, with the certificate that first-admin.sh stored and that ends after hours.
# Nobody can take the token back. On GitLab it works until the job's time limit has passed since the job's start,
# also when the job ends early, so it stays in a file of this job, which goes with the job. On GitHub it ends after
# five minutes, so the file holds no token: oc asks for a new one at each call.
own_token_sign_in() { # own_token_sign_in <name on the cluster> <secret>
  local right holder
  # jq reads GitLab's token from the environment, so it is never part of a command line.
  if [[ "$forge" == gitlab && -n "${GITLAB_CLUSTER_TOKEN:-}" ]]; then
    holder='{token: env.GITLAB_CLUSTER_TOKEN}'
  elif [[ "$forge" == github && -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]]; then
    # shellcheck disable=SC2016  # jq expands them, not the shell
    holder='{exec: {apiVersion: "client.authentication.k8s.io/v1", interactiveMode: "Never", command: $command, args: [$name]}}'
  else
    die "cluster $CLUSTER accepts the ID token of its pipeline's job and no password; run this target there"
  fi
  KUBECONFIG="$(mktemp)"
  FIRST_KUBECONFIG="$(mktemp)"
  export KUBECONFIG
  trap 'rm -f "$KUBECONFIG" "$FIRST_KUBECONFIG"' EXIT
  jq -n --arg server "$CLUSTER_API_URL" --arg name "$CLUSTER" --arg command "$ROOT/scripts/github-cluster-token.sh" '
    {apiVersion: "v1", kind: "Config", "current-context": "job",
    clusters: [{name: "cluster", cluster: {server: $server}}],
    users: [{name: "job", user: '"$holder"'}],
    contexts: [{name: "job", context: {cluster: "cluster", user: "job"}}]}' >"$KUBECONFIG"
  unset GITLAB_CLUSTER_TOKEN

  reach_cluster
  # The issuer takes some minutes to become effective after the create.
  wait_until "${LOGIN_WAIT_SECONDS:-600}" "the cluster knows this job as $1" known_as "$1"
  JOB_NAME_ON_CLUSTER="$(read_cluster job_name)"
  # "no" and "no answer" are two things. Only a clear "no" may bring in the temporary administrator.
  right="$(read_cluster administrator_right)"
  if [[ "$right" == no ]]; then
    [[ "$(basename "$0")" == bootstrap.sh ]] || die "this job has no right on the cluster yet; run bootstrap first"
    printf '%s' "$2" | jq -er '.first_kubeconfig | select(. != "")' >"$FIRST_KUBECONFIG" ||
      die "AWS holds no certificate of a temporary administrator; plan and apply once more"
    wait_until "${APPLY_WAIT_SECONDS:-120}" "the temporary administrator gives this job its right (if its hours are over, raise first_admin in the cluster's file, then plan and apply)" \
      give_right "$JOB_NAME_ON_CLUSTER"
    rm -f "$FIRST_KUBECONFIG"
    wait_until "${APPLY_WAIT_SECONDS:-120}" "this job may administer the cluster" may_administer
  fi
}

# give_right <name>: one name and no group. Applying it again changes nothing.
give_right() {
  jq -n --arg user "$1" '{apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRoleBinding",
    metadata: {name: "cluster-lifecycle-access"},
    roleRef: {apiGroup: "rbac.authorization.k8s.io", kind: "ClusterRole", name: "cluster-admin"},
    subjects: [{apiGroup: "rbac.authorization.k8s.io", kind: "User", name: $user}]}' |
    oc --kubeconfig "$FIRST_KUBECONFIG" apply -f - --request-timeout=30s
}

# known_as <name>: the name that the cluster gives to this token is the one that the right belongs to.
# The cluster puts the issuer and a # before the subject. Without them it is the same one job, because
# this cluster has one issuer.
known_as() {
  local name
  name="$(job_name)" || return
  [[ "$name" == "$1" || "$name" == "${1#*#}" ]] || { echo "the cluster calls this job $name"; return 1; }
}

job_name() { oc auth whoami -o jsonpath='{.status.userInfo.username}' --request-timeout=30s; }

# The cluster's own word, "yes" or "no". The command also fails with "no", so its exit status says nothing,
# and it can put a reason behind the "no".
administrator_right() {
  local answer
  answer="$(oc auth can-i '*' '*' --all-namespaces --request-timeout=30s)" || true
  answer="${answer%% - *}"
  [[ "$answer" == yes || "$answer" == no ]] || return 1
  printf '%s\n' "$answer"
}

may_administer() { [[ "$(administrator_right)" == yes ]]; }

# The password goes to oc on standard input, so it is never part of a command line.
sign_in_once() {
  printf '%s\n' "$2" | oc login "$CLUSTER_API_URL" --username "$1"
}

# read_cluster <command...>: one read of the cluster. A name lookup or a connection can fail for a
# moment, so the read is tried a few times before the job gives up. Its output is the answer.
read_cluster() {
  local try answer
  for try in 1 2 3 4 5 6; do
    if answer="$("$@")" && [[ -n "$answer" ]]; then
      printf '%s\n' "$answer"
      return 0
    fi
    [[ "$try" -eq 6 ]] || sleep "${WAIT_STEP_SECONDS:-15}"
  done
  die "the cluster did not answer after 6 tries: $*"
}

# The cluster operators that are not settled, one line each, with their own words. It reads the answer of
# "oc get clusteroperators -o json" on standard input, and no line means that all are settled. An operator is
# settled when it says itself that it is available and that it is not degraded. No word about it is no "yes".
unsettled_operators() {
  jq -r 'if (.items | length) == 0 then "the cluster lists no operator" else empty end,
    (.items[] | . as $operator
      | [ (["Available", "True"], ["Degraded", "False"]) as [$type, $good]
          | ([$operator.status.conditions[]? | select(.type == $type)][0] // {status: "not reported"})
          | select(.status != $good)
          | "\($type) is \(.status), \(.message // "no message" | gsub("\\s+"; " ") | .[0:200])" ]
      | select(length > 0)
      | "\($operator.metadata.name) is not settled: \(join("; "))")'
}

# What Argo CD says about the root Application. The functions after this one read that answer on standard input, so that
# everything a job says about it comes from one look.
read_application() { oc get application/cluster-config -n openshift-gitops -o json --request-timeout=30s; }

# The answer as one line of JSON: the commit, whether the cluster matches it, whether the objects work, and how the last
# sync ended. While a sync that somebody has asked for has not begun, Argo CD still shows the one before: that is "Requested".
application_report() {
  jq -c '.status as $now | {revision: $now.sync.revision, sync: $now.sync.status, health: $now.health.status,
    operation: (if .operation == null or ($now.operationState.phase | IN("Running", "Terminating"))
      then $now.operationState.phase else "Requested" end)}'
}

# For jq, about Argo CD's answer: the cluster matches Git, and the last sync failed, but it was of another commit than the
# one that stands now. So the commit that stands has had no sync of its own yet. If Argo CD does not name both, it is false.
# shellcheck disable=SC2016 # jq's own variables
failed_for_another_commit='def failed_for_another_commit: .status.operationState as $last | .status.sync as $now
  | $now.status == "Synced" and ($last.phase | IN("Failed", "Error"))
    and all($now.revision, $last.syncResult.revision; . // "" | length > 0) and $now.revision != $last.syncResult.revision;'

# What to do about an Application that is not settled. It says nothing when it has no advice.
application_advice() {
  jq -r "$failed_for_another_commit"'
    def short: gsub("\\s+"; " ") | .[0:200];
    failed_for_another_commit as $of_another | .status as $now | ($now.operationState // {}) as $last
    | if $now.sync.status == "Unknown" then
        "Argo CD cannot compare the cluster with Git: \([$now.conditions[]?.message][0] // "no reason given" | short)"
      elif $last.phase | IN("Failed", "Error") then
        "The last sync ended as \($last.phase): \($last.message // "no reason given" | short)",
        (if $of_another then
          "The cluster matches Git again. If the refused commit was only taken back, run bootstrap again: it starts the sync that is missing."
        elif $now.sync.status == "Synced" then
          "Bootstrap starts no other sync of this commit. Repair what the reason names: merge the repair, or start one sync by hand in Argo CD."
        else empty end)
      elif $last.phase == "Running" then
        "A sync still runs, or Argo CD tries a refused commit again for about five minutes. Verify again later. It says: \($last.message // "nothing" | short)"
      else empty end'
}

# Argo CD says that something does not come up, but not what. The pods know it. So this names, in one line, each pod that
# is not ready in the namespaces of all Applications, and each namespace that this job could not read. It says nothing if
# there is neither.
pods_not_ready() {
  local namespaces space pods
  namespaces="$(oc get applications.argoproj.io -n openshift-gitops -o json --request-timeout=30s 2>/dev/null |
    jq -r '[.items[].status.resources[]?.namespace // empty] | unique[]')" || return 0
  for space in $namespaces; do
    if pods="$(oc get pods -n "$space" -o json --request-timeout=30s 2>/dev/null)"; then
      printf '%s\n' "$pods"
    else jq -nc --arg space "$space" '{unread: $space}'; fi
  done | jq -rs 'map(.unread // empty) as $unread | map(.items[]? | select(.status.phase != "Succeeded")
      | select(any(.status.conditions[]?; .type == "Ready" and .status == "True") | not)
      | ([.status.initContainerStatuses[]?, .status.containerStatuses[]? | .state.waiting.reason // empty][0]
        // if .status.phase == "Running" then "runs, but is not ready" else .status.phase end) as $why
      | "\(.metadata.name) in \(.metadata.namespace) (\($why))")
    | (select(length > 0) | "These pods are not ready, and oc logs or oc describe pod says why: " + join(", ")),
      ($unread | select(length > 0) | "This job could not read the pods in: " + join(", "))'
}

# Settled means all three at once. Synced alone, or Healthy alone, is not enough. If somebody has created the Application
# again, the cluster can match Git already. Argo CD then starts no sync, so there is no last operation to judge.
application_settled() {
  application_report |
    jq -e '.sync == "Synced" and .health == "Healthy" and (.operation | IN("Succeeded", null))'
}
