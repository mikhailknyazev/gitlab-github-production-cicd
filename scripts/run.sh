#!/usr/bin/env bash
# Purpose: turn "demo.plan" into one checked call of scripts/plan.sh for clusters/demo.
# Common failure: passing a cluster name straight from a form field into a shell command.
set -euo pipefail
cd "$(dirname "$0")/.."

request="${1:?Usage: scripts/run.sh <cluster>.<target> [github|gitlab|local] [GitLab branch and HTTPS project URL]}"
cluster="${request%.*}"
target="${request##*.}"

# The name comes from a person or a form, so it is checked before anything uses it.
if [[ ! "$cluster" =~ ^[a-z][-a-z0-9]{1,18}[a-z0-9]$ ]]; then
  echo "Stopped: '$cluster' is not a valid cluster name" >&2
  exit 2
fi
case "$target" in
  plan | apply | bootstrap | verify | destroy) ;;
  *)
    echo "Stopped: '$target' is not a target. Use plan, apply, bootstrap, verify or destroy." >&2
    exit 2
    ;;
esac
if [[ ! -x "scripts/$target.sh" ]]; then
  echo "Stopped: scripts/$target.sh is missing" >&2
  exit 2
fi

exec "scripts/$target.sh" "$cluster" "${2:-local}" "${3:-}" "${4:-}"
