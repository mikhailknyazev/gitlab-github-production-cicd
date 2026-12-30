#!/usr/bin/env bash
# Purpose: the step after the checkout in every lifecycle job on GitHub. It checks the cluster's
# name before a command line uses it, that the run is on main, and that the person who started
# this attempt is on the list of deployers. GitLab has a guard of its own, gitlab-guard.sh.
#
#   scripts/guard.sh <github|gitlab> needs CLUSTER; on GitHub also LIFECYCLE_ACTORS, a list divided by spaces
#
# Common failure: checking the person once, in a job of its own at the start of the run. "Re-run
# failed jobs" keeps that job's old success, so the person who starts the re-run is never checked.
set -euo pipefail

stop() {
  printf 'Stopped: %s\n' "$*" >&2
  exit 1
}

# The same pattern as scripts/run.sh. The name itself is not printed: it has not been checked yet.
[[ "${CLUSTER:-}" =~ ^[a-z][-a-z0-9]{1,18}[a-z0-9]$ ]] ||
  stop "the cluster name is not 3 to 20 lowercase letters, digits or hyphens"

# The pipeline passes its forge as a literal. GitLab decides who may run a protected job.
case "${1:-local}" in
  github) ;;
  gitlab | local) exit 0 ;;
  *) stop "give github, gitlab or local as the forge" ;;
esac

[[ "${GITHUB_REF:-}" == refs/heads/main ]] || stop "start this run on main"
# The person who started this attempt. After a re-run, GITHUB_ACTOR still names the first person.
person="${GITHUB_TRIGGERING_ACTOR:-}"
[[ -n "$person" ]] || stop "GitHub did not say who started this attempt"
set -f # a name in the list is a word, never a file pattern
for allowed in ${LIFECYCLE_ACTORS:-}; do
  if [[ "$allowed" == "$person" ]]; then
    echo "Started by $person on main, for cluster $CLUSTER."
    exit 0
  fi
done
stop "$person is not on the list of deployers"
