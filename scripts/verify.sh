#!/usr/bin/env bash
# Purpose: read, and only read, whether the cluster is the one that was asked for: what Red Hat
# reports, what the cluster reports, and what Argo CD reports. Every check runs. One summary ends it.
# Common failure: a verify step that stops at the first problem, or one that "fixes" what it finds.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh" "$@"
need terraform jq oc

# Reading outputs needs the state and nothing else, so this job never holds the Red Hat credential.
tf_init
outputs="$(tf output -json)"
output() { jq -r --arg name "$1" '.[$name].value // ""' <<<"$outputs"; }

problems=0
check() { # check <description> <command...>
  local description="$1"
  shift
  if "$@" >/dev/null 2>&1; then echo "ok    $description"; else
    echo "WRONG $description"
    problems=$((problems + 1))
  fi
}

echo "== What Red Hat reports, from Terraform's outputs"
check "the cluster's state is ready (it is: $(output state))" test "$(output state)" = ready

cluster_sign_in

echo "== What the cluster reports"
check "the stored API address is the one in Terraform's outputs" test "$CLUSTER_API_URL" = "$(output api_url)"
# An apply that adds workers ends before their machines have started. So the workers, and only they, get some
# minutes. The number comes from Terraform: the sum of all pools, and the smallest number of a pool that scales itself.
wanted="$(output workers)"
if [[ -z "$wanted" ]]; then
  echo "      Terraform's state does not say how many workers Git asks for, so one is enough here. The next apply records it."
  wanted=1
fi
[[ "$wanted" =~ ^[0-9]+$ ]] || die "Terraform's output workers is not a number: $wanted"
# During an upgrade, the old worker is closed to new pods and then deleted. It does not count any more.
in_service() { jq '.items |= map(select(.metadata.deletionTimestamp == null and .spec.unschedulable != true))'; }
workers_ready() {
  in_service | jq -e --argjson wanted "$wanted" '(.items | length) >= $wanted and
    all(.items[]; any(.status.conditions[]; .type == "Ready" and .status == "True"))'
}
workers_started() { oc get nodes -o json --request-timeout=30s | workers_ready; }
# In a shell of its own, because a wait that has run out must not end the other checks.
(wait_until "${WORKERS_WAIT_SECONDS:-600}" "the workers have started" workers_started) || true
nodes="$(read_cluster oc get nodes -o json --request-timeout=30s)"
check "there are at least $wanted worker nodes and every one is Ready ($(in_service <<<"$nodes" | jq '.items | length') found)" \
  workers_ready <<<"$nodes"
closed="$(jq -r '[.items[] | select(.metadata.deletionTimestamp != null or .spec.unschedulable == true) | .metadata.name] | join(", ")' <<<"$nodes")"
[[ -z "$closed" ]] || echo "      Not counted, because they take no new pods: $closed"
operators="$(read_cluster oc get clusteroperators -o json --request-timeout=30s)"
unsettled="$(unsettled_operators <<<"$operators")"
check "every cluster operator is Available and none is Degraded" test -z "$unsettled"
[[ -z "$unsettled" ]] || echo "${unsettled//$'\n'/; }"
versions="$(read_cluster oc get clusterversion version -o json --request-timeout=30s)"
version="$(jq -r '.status.desired.version // "no version"' <<<"$versions")"
# The wanted version stands there from an upgrade's first minute. Only the newest entry of the cluster's own
# history says whether that version is complete.
complete="$(jq -r '(.status.history // [])[0] // {} | select(.state == "Completed") | .version' <<<"$versions")"
moving=""
# An upgrade goes on for minutes after its apply has ended, and the state learns the new version only with
# the next apply. So the cluster may run what Git asks for, or still what the state recorded.
asked="$(sed -nE 's/^openshift_version[[:space:]]*=[[:space:]]*"([^"]*)".*/\1/p' "$VAR_FILE")"
recorded="$(output current_version)"
check "the cluster runs $version; Git asks for $asked, and Terraform's state recorded $recorded" \
  grep -qxF -- "$version" <<<"$asked"$'\n'"$recorded"
if [[ "$version" != "$complete" ]]; then
  moving=", but its version is not complete yet"
  echo "      The cluster does not call $version complete yet. Verify again later. It says: $(jq -r '
    [.status.conditions[]? | select(.type == "Progressing") | .message // empty | gsub("\\s+"; " ")][0] // "nothing"' <<<"$versions")"
elif [[ "$version" == "$recorded" && "$version" != "$asked" ]]; then
  echo "      An upgrade still runs, or its apply is still to come."
elif [[ "$version" == "$asked" && "$version" != "$recorded" ]]; then
  echo "      The upgrade has ended. The next apply brings the state up to date."
fi

echo "== What Argo CD reports"
instance="$(read_cluster oc get argocd/openshift-gitops -n openshift-gitops \
  -o jsonpath='{.status.phase}' --request-timeout=30s)"
check "the default Argo CD instance is Available" test "$instance" = Available
application="$(read_cluster read_application)"
echo "      $(application_report <<<"$application")"
check "cluster-config is Synced, Healthy and its last operation Succeeded" application_settled <<<"$application"
advice="$(application_advice <<<"$application")"
[[ -z "$advice" ]] || while IFS= read -r line; do echo "      $line"; done <<<"$advice"

[[ "$problems" -eq 0 ]] || die "$problems of the checks above failed for $CLUSTER"
echo "Verified $CLUSTER$moving. Nothing was changed."
