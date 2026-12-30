#!/bin/sh
# Git selects this helper for one URL. Check the exact recipient again because
# Git's URL matching can also select a helper for a path below the configured path.
[ "${3:-}" = get ] || exit 0
protocol=''
host=''
path=''
username=''
while IFS= read -r field && [ -n "$field" ]; do
  case "$field" in
    protocol=*) protocol=${field#*=} ;;
    host=*) host=${field#*=} ;;
    path=*) path=${field#*=} ;;
    username=*) username=${field#*=} ;;
  esac
done
[ "$protocol" = https ] && [ "$host" = "$1" ] && [ "$path" = "$2" ] &&
  [ "$username" = gitlab-ci-token ] && [ -n "${CI_JOB_TOKEN:-}" ] || exit 1
printf 'password=%s\n\n' "$CI_JOB_TOKEN"
