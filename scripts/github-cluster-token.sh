#!/usr/bin/env bash
# Purpose: a GitHub job's own ID token for one cluster whose file sets sign_in. oc runs this before it calls the
# cluster, because lib.sh wrote it into the job's sign-in file. GitHub's token ends after five minutes and a
# bootstrap can wait for an hour, so each call of oc gets a token of its own, and none is ever kept in a file.
# The answer also names the token's end, half a minute early, so that one long call asks for the next token in time.
# Common failure: asking once at the start of the job. The first minutes are green, then every call is "Unauthorized".
set +x
set -euo pipefail
cluster="${1:?Give a cluster name}"

# What allows the job to ask reaches curl on standard input, so it is never part of a command line.
printf 'header = "Authorization: Bearer %s"\n' "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:?the job needs the permission id-token: write}" |
  curl -q --config - --fail --silent --show-error --max-time 20 --retry 3 \
    "${ACTIONS_ID_TOKEN_REQUEST_URL:?the job needs the permission id-token: write}&audience=urn:rosa-cluster:$cluster" |
  jq -ce '(.value // error("GitHub gave no token")) as $token
    | ($token | split(".")[1] | gsub("-"; "+") | gsub("_"; "/") | @base64d | fromjson | .exp - 30 | todate) as $ends
    | {apiVersion: "client.authentication.k8s.io/v1", kind: "ExecCredential", status: {token: $token, expirationTimestamp: $ends}}'
