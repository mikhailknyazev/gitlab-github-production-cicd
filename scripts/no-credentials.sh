#!/usr/bin/env bash
# Purpose: prove that the quality gate holds no credential. It stops when the job can see a cloud,
# Red Hat or cluster sign-in, or the means to ask for one: in its environment, in a file, or from
# the machine that it runs on.
# Common failure: a secret or variable added for a whole organization or group, which then
# silently reaches every job, including the one that runs code nobody has reviewed.
set -euo pipefail

found=0
stop() {
  echo "Stopped: $* in a job that must hold no credential" >&2
  found=1
}

# 1. The environment. The name is printed. The value never is.
for name in \
  AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE \
  AWS_PROFILE AWS_CONTAINER_CREDENTIALS_RELATIVE_URI AWS_CONTAINER_CREDENTIALS_FULL_URI \
  RHCS_CLIENT_ID RHCS_CLIENT_SECRET RHCS_TOKEN ROSA_TOKEN \
  ACTIONS_ID_TOKEN_REQUEST_URL ACTIONS_ID_TOKEN_REQUEST_TOKEN GITLAB_OIDC_TOKEN GITLAB_CLUSTER_TOKEN \
  KUBECONFIG; do
  if [[ -n "${!name:-}" ]]; then
    stop "$name is set"
  fi
done

# 2. Files. A sign-in can sit in a home folder, or be mounted into a pod, with no variable at all.
for file in \
  "${AWS_SHARED_CREDENTIALS_FILE:-$HOME/.aws/credentials}" "${AWS_CONFIG_FILE:-$HOME/.aws/config}" \
  "$HOME/.kube/config" "${SERVICE_ACCOUNT_TOKEN_FILE:-/var/run/secrets/kubernetes.io/serviceaccount/token}"; do
  if [[ -s "$file" ]]; then
    stop "the file $file exists"
  fi
done

# 3. The machine. A runner on a cloud instance can get a role from the instance itself, with no
# variable and no file. So the AWS CLI is asked who it is, and the right answer is "nobody". The
# question needs no permission. It is asked only where the CLI is installed, so the pipeline
# calls this script once more after it has installed the tools.
# Only the CLI's own "no credentials" answer counts as nobody. Any other failure, such as a
# network error on the way to AWS, means the question was not answered, and that stops the job.
if command -v aws >/dev/null 2>&1; then
  if answer="$(AWS_METADATA_SERVICE_TIMEOUT=1 AWS_METADATA_SERVICE_NUM_ATTEMPTS=1 \
    aws sts get-caller-identity --query Arn --output text --no-cli-pager 2>&1)"; then
    stop "the AWS CLI can sign in without being given anything"
  elif [[ "$answer" != *"Unable to locate credentials"* ]]; then
    stop "the AWS CLI could not say whether it can sign in (its answer: $(tail -n 1 <<<"$answer"))"
  fi
fi
exit "$found"
