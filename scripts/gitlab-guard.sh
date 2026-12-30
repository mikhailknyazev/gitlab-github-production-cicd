#!/usr/bin/env bash
# Source this first in the lifecycle job, in the runner shell. Check names without printing values.
set +x
while IFS= read -r supplied; do
  case "$supplied" in
    CI|CI_*|GITLAB_*|FF_*|RUNNER_TEMP_PROJECT_DIR|RUNNER_ALLOW_HTTP2|HOME|PATH|HOSTNAME|PWD|OLDPWD|SHLVL|LANG|LC_*) ;;
    # Podman sets this one in every container that it starts. Nothing here reads it.
    container) ;;
    *)
      printf 'Stopped: %s must come from the reviewed pipeline, not the job environment.\n' "$supplied" >&2
      return 1
      ;;
  esac
done < <(compgen -e)
unset supplied
export PATH=/usr/local/bin:/usr/bin:/bin

# GitLab always supplies these predefined variables. Require agreement with the reviewed literals.
if [[ ! "${1:-}" =~ ^[a-z][-a-z0-9]{1,18}[a-z0-9]$ ||
      "${CI_PROJECT_URL:-}" != "${3:?give the reviewed GitLab project URL}" ||
      "${CI_DEFAULT_BRANCH:-}" != "${2:?give the reviewed GitLab default branch}" ||
      "${CI_COMMIT_BRANCH:-}" != "$2" || "${CI_COMMIT_REF_PROTECTED:-}" != true ||
      "${CI_DEBUG_TRACE:-false}" != false ]]; then
  printf '%s\n' 'Stopped: use the reviewed GitLab project and protected default branch, with tracing off.' >&2
  return 1
fi

case "${CI_PIPELINE_SOURCE:-}" in
  web|api) ;;
  *)
    printf '%s\n' 'Stopped: start the lifecycle in the GitLab UI or authenticated Pipelines API.' >&2
    return 1
    ;;
esac
