#!/usr/bin/env bash
# Purpose: hand a new cluster over to Git. Install OpenShift GitOps, give Argo CD read access to
# the repository, apply one Application, and wait until the cluster matches Git. Safe to run again.
# Common failure: a bootstrap that grows. Every object added here is one that Git does not manage.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh" "$@"
need oc jq aws

root_application="$ROOT/clusters/$CLUSTER/root-application.yaml"
[[ -f "$root_application" ]] || die "clusters/$CLUSTER/root-application.yaml does not exist"
# The file is shipped with a placeholder. Argo CD would accept it and then fail to read from it.
if grep -q '<url-of-this-repository>' "$root_application"; then
  die "put this repository's address into clusters/$CLUSTER/root-application.yaml first"
fi

cluster_sign_in

echo "== 1 of 5: worker nodes"
# Argo CD's own pods need somewhere to run. A cluster can report ready before its workers do.
workers_ready() {
  oc get nodes -o json --request-timeout=30s |
    jq -e '[.items[] | select(any(.status.conditions[]; .type == "Ready" and .status == "True"))]
           | length >= 2'
}
wait_until "${WORKERS_WAIT_SECONDS:-1200}" "at least two worker nodes are Ready" workers_ready

echo "== 2 of 5: the OpenShift GitOps Operator"
# Its Namespace, OperatorGroup and Subscription. Applying the same file again changes nothing, so
# a dropped connection or a name that does not resolve yet is simply tried again.
wait_until "${APPLY_WAIT_SECONDS:-120}" "the Operator's three objects are applied" \
  oc apply -f "$ROOT/bootstrap/openshift-gitops.yaml" --request-timeout=30s

echo "== 3 of 5: the default Argo CD instance"
# The Operator creates the instance. Until it does, this read fails with "not found" and is repeated.
wait_until "${GITOPS_WAIT_SECONDS:-900}" "Argo CD in openshift-gitops reports Available" \
  oc wait argocd/openshift-gitops -n openshift-gitops \
  --for=jsonpath='{.status.phase}'=Available --timeout=10s
# With one project for each account (docs/setup/several-accounts.md), the shared code is a Git submodule. Argo CD needs
# nothing from it, and its credential cannot read it. So this comes before the first sync, which would fail otherwise.
# The patch names one entry of the list, so that others, such as a proxy, stay. If somebody changes the object between
# the read and the patch, the cluster refuses the patch, and the next try reads again.
submodules_are_off() {
  local argocd patch
  argocd="$(oc get argocd/openshift-gitops -n openshift-gitops -o json --request-timeout=30s)" || return
  patch="$(jq -c '{name: "ARGOCD_GIT_MODULES_ENABLED", value: "false"} as $off
    | (.spec.repo.env // []) as $env
    | ($env | map(.name) | index($off.name)) as $at
    | [{op: "test", path: "/metadata/resourceVersion", value: .metadata.resourceVersion}]
      + if $at != null and $env[$at] == $off then []
        elif $at != null then [{op: "replace", path: "/spec/repo/env/\($at)", value: $off}]
        elif $env != [] then [{op: "add", path: "/spec/repo/env/-", value: $off}]
        elif .spec.repo != null then [{op: "add", path: "/spec/repo/env", value: [$off]}]
        else [{op: "add", path: "/spec/repo", value: {env: [$off]}}] end' <<<"$argocd")" || return
  oc patch argocd/openshift-gitops -n openshift-gitops --type=json --request-timeout=30s -p "$patch" &&
    oc set env deployment/openshift-gitops-repo-server -n openshift-gitops \
      --containers=argocd-repo-server --list --request-timeout=30s |
    grep -x 'ARGOCD_GIT_MODULES_ENABLED=false' &&
    oc rollout status deployment/openshift-gitops-repo-server -n openshift-gitops --timeout=30s
}
if [[ -f "$ROOT/.gitmodules" ]]; then
  wait_until "${REPO_SERVER_WAIT_SECONDS:-300}" "Argo CD leaves Git submodules alone" submodules_are_off
fi

echo "== 4 of 5: Argo CD's read access to this repository"
# If the Git server's certificate comes from your own authority, Argo CD refuses the server until it has that authority's
# certificate under the server's name. It is no secret, so it is a reviewed file of this repository.
authority="$ROOT/bootstrap/git-server-ca.pem"
argo_cd_knows_authority() {
  oc patch configmap/argocd-tls-certs-cm -n openshift-gitops --type=merge --request-timeout=30s \
    -p "$(jq -n --arg server "$git_server" --rawfile pem "$authority" '{data: {($server): $pem}}')"
}
if [[ -f "$authority" ]]; then
  git_server="$(sed -nE 's#^[ -]*repoURL: *"?https://([^/:"]+).*#\1#p' "$root_application" | head -n 1)"
  [[ -n "$git_server" ]] || die "bootstrap/git-server-ca.pem is for a repoURL that begins with https://"
  # Argo CD is Available by now, so this list is there. The short limit keeps all waits below the job's limit.
  wait_until "${AUTHORITY_WAIT_SECONDS:-30}" "Argo CD has the authority of $git_server" argo_cd_knows_authority
fi
if ! stored="$(oc get secret/cluster-config-repository -n openshift-gitops --ignore-not-found \
  -o jsonpath='{.metadata.name}/{.metadata.resourceVersion}' --request-timeout=30s)" ||
  [[ -n "$stored" && ! "$stored" =~ ^cluster-config-repository/[^/]+$ ]]; then
  die "the cluster did not say whether Argo CD has a repository credential already"
fi
if [[ "${GITOPS_REPO_SECRET_ID:-none}" != none ]]; then
  # The credential goes from AWS Secrets Manager into the cluster through a pipe. It is never in
  # Git, never in a file and never on a command line. It holds the address and exactly one way in: a user name with a
  # password, an SSH key, or a GitHub App. jq fails on half a way and on two, because Argo CD would take the password
  # and say nothing. The Secret is written whole, so nothing of an older way in stays behind, whoever wrote it, and
  # no second copy lands in an annotation. jq and oc stand beside the credential, so the log gets no word of theirs.
  # A credential for another repository would take away the access that works now, so its url must be the one that the
  # root Application reads. And the cluster refuses the new Secret if somebody has changed the old one since this look.
  repository="$(sed -nE 's#^[ -]*repoURL: *"?([^" ]+)"?.*#\1#p' "$root_application" | head -n 1)"
  verb=create
  [[ -z "$stored" ]] || verb=replace
  if ! aws secretsmanager get-secret-value --secret-id "$GITOPS_REPO_SECRET_ID" \
    --query SecretString --output text --no-cli-pager |
    jq -e --arg repository "$repository" --arg seen "${stored#*/}" 'def given: (type | IN("string", "number")) and tostring != "";
      def address: tostring | ascii_downcase | sub("/$"; "") | sub("[.]git$"; "");
      select($repository != "" and (.url | address) == ($repository | address))
      | . as $secret
      | [["username", "password"], ["sshPrivateKey"], ["githubAppID", "githubAppInstallationID", "githubAppPrivateKey"]]
      | map(select(any(.[]; $secret[.] | given)))
      | select(length == 1) | ["url"] + .[0]
      | select(all(.[]; $secret[.] | given))
      | if .[1] == "githubAppID" then . + ["githubAppEnterpriseBaseUrl"] else . end
      | map(select($secret[.] | given) | {(.): ($secret[.] | tostring)}) | add
      | {
        apiVersion: "v1", kind: "Secret",
        metadata: ({
          name: "cluster-config-repository", namespace: "openshift-gitops",
          labels: {"argocd.argoproj.io/secret-type": "repository"}
        } + if $seen == "" then {} else {resourceVersion: $seen} end),
        data: ({type: "git"} + . | map_values(@base64))
      }' 2>/dev/null |
    oc "$verb" -f - --request-timeout=30s >/dev/null 2>&1; then
    die "the repository credential did not reach the cluster. The secret must hold url, the same address as repoURL in $root_application, and one way in, with nothing of another: username and password, sshPrivateKey, or the three keys of a GitHub App. If it does, somebody may have changed the Secret in the cluster in this minute, so start the job again. If that does not help, ask the cluster: oc auth can-i $verb secrets -n openshift-gitops"
  fi
  echo "Stored the read-only repository credential for Argo CD."
else
  if [[ -n "$stored" ]]; then
    # A setting that got lost looks like a repository that is public now. So the credential goes only after a clear word.
    [[ "${GITOPS_REPO_SECRET_ID:-}" == none ]] ||
      die "Argo CD reads the repository with a credential, and GITOPS_REPO_SECRET_ID is not set. Nothing was removed. Name the secret again. If the repository is public now, set it to none, and bootstrap removes the credential"
    oc delete secret/cluster-config-repository -n openshift-gitops --request-timeout=60s >/dev/null
    echo "Removed the earlier repository credential from the cluster."
  fi
  echo "GITOPS_REPO_SECRET_ID names no secret: Argo CD must be able to read the repository without a credential."
fi

echo "== 5 of 5: the root Application"
wait_until "${APPLY_WAIT_SECONDS:-120}" "the root Application is applied" \
  oc apply -f "$root_application" --request-timeout=30s
# Argo CD asks Git only every few minutes and shows its last answer until then. That answer can be older than the credential
# above, or than the newest commit. So bootstrap asks for a new look now, with a mark on the Application, and believes only
# what Argo CD says after it: Argo CD takes the mark away in the same write that brings its new answer, and notes when it
# looked. The answer to somebody's earlier question would take this job's mark away too. So the cluster sets the mark only if
# no other stands there, if Argo CD has not looked since the read, and only on the Application that was read, not on one
# that was created again under its name.
look_again=argocd.argoproj.io/refresh
ask_for_a_look() { # it prints whom it has asked, and when Argo CD had looked before that
  local application question
  application="$(read_application)" || return
  jq -e --arg mark "$look_again" '.metadata.annotations // {} | has($mark) | not' <<<"$application" >/dev/null || {
    echo "Argo CD has not answered an earlier question. See whether its pods in openshift-gitops run" >&2
    return 1
  }
  sleep 1 # Argo CD notes whole seconds, and the next look must be a later one
  # In the path of a JSON patch, the slash of the mark's name is written as ~1.
  question="$(jq -c --arg mark "/metadata/annotations/argocd.argoproj.io~1refresh" '[
    {op: "test", path: "/metadata/uid", value: .metadata.uid},
    {op: "test", path: (if .status then "/status/reconciledAt" else "/status" end), value: .status.reconciledAt},
    {op: "test", path: $mark, value: null},
    {op: "add", path: $mark, value: "hard"}]' <<<"$application")" || return
  oc patch application/cluster-config -n openshift-gitops --type=json --request-timeout=30s -p "$question" >/dev/null || {
    echo "Argo CD was not asked: the Application has changed in this second, or this job may not change it" >&2
    return 1
  }
  jq -c '{uid: .metadata.uid, looked: .status.reconciledAt}' <<<"$application"
}
asked="$(read_cluster ask_for_a_look)"
echo "Argo CD is asked to look at Git again."
# If a commit that Argo CD could not apply is taken back, the cluster matches Git again. Argo CD then starts no sync, and the
# failed one stays its last. So bootstrap starts one sync of the commit that stands now, which changes nothing.
# It does so only if the failed sync was of another commit, and only if Argo CD names both. So each commit gets one such
# sync at most: if that fails too, the failure is this commit's own, and it stays for a person, also in the next bootstrap.
# It works on the answer on standard input. If Argo CD has changed the object since, the cluster refuses the patch.
one_sync_after_a_revert() {
  local patch
  patch="$(
    jq -ec --arg name "bootstrap $(date -u +%Y-%m-%dT%H:%M:%SZ)" "$failed_for_another_commit"'
      select(failed_for_another_commit and .operation == null)
      | {metadata: {resourceVersion: .metadata.resourceVersion}, operation: {initiatedBy: {username: $name},
          sync: {revision: .status.sync.revision, syncOptions: .spec.syncPolicy.syncOptions}}}'
  )" || return 0
  oc patch application/cluster-config -n openshift-gitops --type=merge --request-timeout=30s -p "$patch" &&
    echo "Argo CD's last sync failed for another commit. Bootstrap has started one for the commit that stands now." >&3
}
# If it does not settle, the log ends with one line that holds everything: Argo CD's own reason and the way out, as in
# verify, then the pods that are not ready, then Argo CD's report. The wait keeps only the last line of an answer.
# If Argo CD could not even begin to look, it notes no time and reports Unknown. That is an answer too.
application_settled_or_why() {
  local application why
  application="$(read_application)" || return 1
  why="$(jq -r --arg mark "$look_again" --argjson asked "$asked" 'if .metadata.uid != $asked.uid then
      "Somebody has deleted the Application cluster-config and created it again while this job ran. Run bootstrap again"
    elif (.metadata.annotations // {} | has($mark))
      or (.status.reconciledAt <= $asked.looked and .status.sync.status != "Unknown") then
      "Argo CD has not looked at Git again since this job asked for it. See whether its pods in openshift-gitops run"
    else empty end' <<<"$application")" || return 1
  [[ -z "$why" ]] || {
    echo "$why"
    return 1
  }
  application_settled <<<"$application" >/dev/null && return
  one_sync_after_a_revert <<<"$application"
  why="$({
    application_advice <<<"$application" &&
      if application_report <<<"$application" | jq -e '.health != "Healthy"' >/dev/null; then pods_not_ready; fi &&
      application_report <<<"$application"
  } 2>&1)"
  echo "${why//$'\n'/ | }"
  return 1
}
wait_until "${SYNC_WAIT_SECONDS:-900}" "cluster-config is Synced, Healthy and its last operation Succeeded" \
  application_settled_or_why 3>&1 # the wait shows only its last answer, and descriptor 3 goes past it into the log

# Red Hat reports a cluster as ready while some of its own operators still roll out, monitoring the longest.
# Bootstrap waits for them here, so that the next step, verify, can judge at its first look.
operators_settled() {
  local operators unsettled
  operators="$(oc get clusteroperators -o json --request-timeout=30s)" || return
  unsettled="$(unsettled_operators <<<"$operators")" || return
  [[ -z "$unsettled" ]] || {
    echo "${unsettled//$'\n'/; }"
    return 1
  }
}
wait_until "${OPERATORS_WAIT_SECONDS:-600}" "every cluster operator is Available and none is Degraded" operators_settled

echo "Bootstrapped $CLUSTER. Argo CD reports: $(read_application | application_report)"
