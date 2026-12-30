# The full listings behind the article's Parts 2 and 6

Read these three excerpts before you change the pipeline files. They show who and what may start a job, which inputs it takes, and how a job gets its Red Hat secret.

## What all five lifecycle jobs share

You set the job image, the queue and the first safety check in one place, and all five jobs follow. The lifecycle pipeline file, `ci/lifecycle.gitlab-ci.yml`, holds the jobs plan, apply, bootstrap, verify and destroy. The main file, `.gitlab-ci.yml`, gives it its inputs: the cluster's name, the default branch and the project's address. The default branch is `main`, and the pipeline's AWS roles trust this branch (the article's Part 4). If your default branch has another name, change both together. What the jobs share stands in one *hidden job*, whose name begins with a dot and which never runs by itself. Each of the five extends it:

```yaml
# In full: the lifecycle pipeline file's inputs, which the main file sets, and the hidden job that every lifecycle job extends
spec:
  inputs:
    cluster:
      regex: ^([a-z][-a-z0-9]{1,18}[a-z0-9])?$
    default_branch:
      regex: ^[a-zA-Z0-9][a-zA-Z0-9._/-]*$
    project_url:
      regex: '^https://[a-zA-Z0-9.-]+(:[0-9]+)?(/[a-zA-Z0-9_.-]+){2,}$'
---
.lifecycle:
  # Pin a Linux image with sh, Bash, /usr/bin/printenv, curl, unzip, tar, make, jq and Git by digest.
  image:
    name: "<registry>/<image>@sha256:<digest>"
    entrypoint:
      - /bin/sh
      - -c
      - |
        if [ ! -x /usr/bin/printenv ]; then
          printf '%s\n' 'Stopped: the job image needs /usr/bin/printenv.' >&2
          exit 1
        fi
        for startup_name in BASH_ENV ENV SHELLOPTS BASHOPTS PS4; do
          if /usr/bin/printenv "$startup_name" >/dev/null; then
            printf 'Stopped: %s was supplied before the runner shell.\n' "$startup_name" >&2
            exit 1
          fi
        done
        export PATH=/usr/local/bin:/usr/bin:/bin
        exec "$@"
      - --
  # Give the runner with this tag a new machine for each job. On a shared machine, Docker's cache volumes or a
  # cache_dir can carry files from one job to the next.
  tags: [lifecycle]
  # One job at a time for one cluster, across all pipelines of the project.
  resource_group: cluster-$[[ inputs.cluster ]]
  # An authenticated UI or API start on the protected default branch, with a named cluster.
  rules:
    - if: >-
        ($CI_PIPELINE_SOURCE == "web" || $CI_PIPELINE_SOURCE == "api")
        && $CI_COMMIT_BRANCH == "$[[ inputs.default_branch ]]"
        && $CI_COMMIT_REF_PROTECTED == "true" && "$[[ inputs.cluster ]]" != ""
  # Your values go here: the Region, the state bucket, the name of the set of roles and the AWS account. If you
  # change ROLE_SET_NAME, change the five "aud: urn:cluster-lifecycle:" lines below too.
  before_script:
    - >-
      source scripts/gitlab-guard.sh '$[[ inputs.cluster ]]' '$[[ inputs.default_branch ]]'
      '$[[ inputs.project_url ]]' || exit 1
    - >-
      export AWS_REGION=us-east-1 STATE_REGION=us-east-1
      STATE_BUCKET=example-rosa-state ROLE_SET_NAME=cluster-lifecycle
    - HOME="$(mktemp -d /tmp/rosa-ci-home.XXXXXXXX)"
    - export HOME
    - role_prefix="arn:aws:iam::123456789012:role/$ROLE_SET_NAME"
    - tools_dir="$(mktemp -d /tmp/rosa-ci-tools.XXXXXXXX)/bin"
    - scripts/install-tools.sh "$tools_dir"
    - export PATH="$tools_dir:/usr/local/bin:/usr/bin:/bin"
```

Keep two things in mind when you change a job in this file:

- **A job with rules of its own:** GitLab does not merge lists. If a job has its own `rules` or `before_script`, they replace the shared ones completely. With a short rule of its own, a manual job can also appear in merge requests, with code that nobody has reviewed. With a `before_script` of its own, it runs without the guard. So repeat the full list there, as the job `apply` does.
- **Harmless variables that stop a job:** the guard also stops at a variable that a runner or a job image sets, such as `HTTPS_PROXY`. If your network needs a proxy, export the variable in `before_script`, right after the guard.

## The sign-in to the cluster

Bootstrap and verify can sign in without putting the administrator's password on a command line or leaving a session open. Apply has stored the administrator's sign-in in AWS Secrets Manager as `rosa/<cluster>/admin` (the article's Part 6). Bootstrap and verify read it with the access role, which can read only the secrets of the clusters on its list (the article's Part 4). Both call this function:

```bash
# The cluster sign-in function, in full, with the helper that passes the password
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

# The password goes to oc on standard input, so it is never part of a command line.
sign_in_once() {
  printf '%s\n' "$2" | oc login "$CLUSTER_API_URL" --username "$1"
}
```

`reach_cluster` first waits until the API answers at all. So the log tells a closed network path, which is a matter for the network team, from a refused sign-in. A cluster whose file sets `sign_in` has no password. For it, `own_token_sign_in` uses the job's own ID token ([`sign-in-without-a-password.md`](../setup/sign-in-without-a-password.md)).

## The credential for a private repository

Argo CD can read your private repository although its credential is never in Git, in a file or on a command line. You store it in AWS Secrets Manager as JSON with `url` and one way in: `username` and `password`, an SSH key, or the three keys of a GitHub App. `url` must be the address that the root Application reads (`repoURL`), otherwise bootstrap stops and leaves the present credential alone. It passes the credential straight into the cluster; `root_application` is the path of `clusters/<name>/root-application.yaml`:

```bash
# The part of bootstrap's step 4 that pipes the repository credential into a Secret, in full
echo "== 4 of 5: Argo CD's read access to this repository"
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
    oc delete secret/cluster-config-repository -n openshift-gitops --request-timeout=60s >/dev/null || die "the repository credential was not removed"
    echo "Removed the earlier repository credential from the cluster."
  fi
  echo "GITOPS_REPO_SECRET_ID names no secret: Argo CD must be able to read the repository without a credential."
fi
```
