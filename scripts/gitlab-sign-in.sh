#!/usr/bin/env bash
# Purpose: on GitLab, exchange the job's ID token for a short AWS session and put that session
# into the job's environment. Source it after the guard with the reviewed role and duration.
#
#   source scripts/gitlab-sign-in.sh <role-arn> <seconds>      needs GITLAB_OIDC_TOKEN and AWS_REGION
#
# Common failure: a session that is shorter than the job. Nothing renews it, so the job loses
# its sign-in in the middle of an apply. Ask for the role's full session length.

# Tracing would print the token and the session. It stays off for the rest of the job.
set +x

gitlab_sign_in() {
  local name session token_file access_key secret_key session_token extra role="${1:-}" seconds="${2:-}"
  if [[ -z "$role" || ! "$seconds" =~ ^[0-9]+$ ]]; then
    echo "Stopped: give the reviewed role ARN and session duration" >&2
    return 1
  fi
  for name in GITLAB_OIDC_TOKEN AWS_REGION; do
    if [[ -z "${!name:-}" ]]; then
      echo "Stopped: $name is not set for this job" >&2
      return 1
    fi
  done

  # The token reaches the AWS CLI through a file of this job's own. A command line can be read
  # by every process on the runner.
  token_file="$(umask 077 && mktemp)"
  printf '%s' "$GITLAB_OIDC_TOKEN" >"$token_file"

  # AWS checks the token's signature, audience and subject against the role's trust policy.
  # The answer goes into a variable, never to the log.
  if ! session="$(aws sts assume-role-with-web-identity \
    --role-arn "$role" \
    --role-session-name "gitlab-${CI_PROJECT_ID:-0}-${CI_JOB_ID:-0}" \
    --web-identity-token "file://$token_file" \
    --duration-seconds "$seconds" \
    --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' \
    --output text --no-cli-pager)"; then
    rm -f "$token_file"
    echo "Stopped: AWS refused the sign-in. Compare the token's audience and subject with the role's trust policy." >&2
    return 1
  fi
  rm -f "$token_file"

  if [[ "$session" == *$'\n'* ]] ||
    ! read -r access_key secret_key session_token extra <<<"$session" ||
    [[ -z "$access_key" || -z "$secret_key" || -z "$session_token" || -n "$extra" ||
      "$access_key" == None || "$secret_key" == None || "$session_token" == None ]]; then
    echo "Stopped: AWS did not return a complete session." >&2
    return 1
  fi
  export AWS_ACCESS_KEY_ID="$access_key" AWS_SECRET_ACCESS_KEY="$secret_key" AWS_SESSION_TOKEN="$session_token"
  # The token has done its work. Later commands in this job do not need to see it.
  unset GITLAB_OIDC_TOKEN
  echo "Signed in to AWS as role ${role##*/} for $seconds seconds."
}

gitlab_sign_in "$@"
