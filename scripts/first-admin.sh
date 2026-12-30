#!/usr/bin/env bash
# Purpose: the way in for the first bootstrap of a cluster whose file sets sign_in. Such a cluster has no
# administrator with a password. Red Hat gives a temporary one, a certificate that ends after hours, and it is
# stored where the password would lie. apply.sh calls this last, with both of its sign-ins still in place.
# Common failure: leaving this to Terraform (rhcs_break_glass_credential). The certificate would then lie in the
# state, which the plan role reads, and every later plan would have to read it at Red Hat once more.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh" "$@"
need terraform aws jq curl

outputs="$(tf output -json)"
jq -es 'length == 1 and (.[0] | type == "object")' <<<"$outputs" >/dev/null ||
  die "Terraform did not return one set of cluster outputs"
wanted="$(jq -c 'if .sign_in.value then {cluster_id: .cluster_id.value, api_url: .api_url.value} + .sign_in.value else empty end' <<<"$outputs")"
[[ -n "$wanted" ]] || exit 0
secret="$(jq -er .admin_secret_name.value <<<"$outputs")"
# Named in both calls: in another region the secret "does not exist", and that would read as "nothing stored".
region="$(jq -er .region.value <<<"$outputs")"

umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# One temporary administrator for each cluster, job name and number. A person who needs another one raises
# first_admin in the cluster's file. No answer from AWS is not "nothing stored": then this stops.
if aws secretsmanager get-secret-value --region "$region" --secret-id "$secret" \
  --query SecretString --output text --no-cli-pager >"$work/stored" 2>"$work/answer"; then
  jq -es 'length == 1 and (.[0] | type == "object")' "$work/stored" >/dev/null ||
    die "AWS did not return a complete stored administrator record"
  if jq -e --argjson wanted "$wanted" 'del(.first_kubeconfig) == $wanted and
    (.first_kubeconfig | type == "string" and length > 0)' "$work/stored" >/dev/null; then
    echo "The temporary administrator of $CLUSTER was made before. Nothing to do."
    exit 0
  fi
elif ! grep -q ResourceNotFoundException "$work/answer"; then
  cat "$work/answer" >&2
  die "AWS did not say what the secret $secret holds"
fi

# Each call signs in anew, because the waits below can outlast one access token.
red_hat() { # red_hat <path below the cluster's temporary administrators> [curl's options]
  local path="$1" access
  shift
  # The sign-in's words stay apart. curl also writes an error for a try that a later one made good, and beside
  # a lost answer to the request that would look like a refusal of the request.
  access="$(red_hat_access 2>"$work/signed")" || {
    cat "$work/signed" >&2
    echo "Red Hat's sign-in service refused the service account" >&2
    return 1
  }
  printf 'header = "Authorization: Bearer %s"\n' "$access" |
    curl -q --config - --fail-with-body --silent --show-error --max-time 30 "$@" \
      "https://api.openshift.com/api/clusters_mgmt/v1/clusters/$(jq -r .cluster_id <<<"$wanted")/break_glass_credentials$path"
}

# A refusal has made nothing, and right after the create it can pass by itself (400 "not ready", 429, 503):
# then the script asks again for five minutes. After a lost answer or another error of the service it does
# not: a certificate that nobody has seen may exist. It ends after its hours, and the next apply asks for
# another. Without an end Red Hat would give it a day.
request="$(jq -nc --argjson hours 4 '{expiration_timestamp: (now + $hours * 3600 | floor | todate)}')"
asked=$SECONDS
said_no() { # A gateway sends 408 and 503 too, also for a request that arrived. Only Red Hat's own error is a "no".
  grep -Eq 'error: 4(0[024-79]|[1-9][0-9])' "$work/refusal" ||
    { grep -Eq 'error: (408|503)' "$work/refusal" && jq -e '.kind == "Error"' <<<"${made:-null}" >/dev/null 2>&1; }
}
until made="$(red_hat "" --header "Content-Type: application/json" --data "$request" 2>"$work/refusal")"; do
  # A gateway in front of the service answers with a web page, which jq cannot read.
  reason="$(tail -n 1 "$work/refusal"); $(jq -r '.reason // "no reason"' <<<"${made:-null}" 2>/dev/null || echo "no reason")"
  if ! said_no || ((SECONDS - asked >= ${FIRST_ADMIN_ASK_SECONDS:-300})); then
    die "Red Hat gave no temporary administrator: $reason"
  fi
  echo "Red Hat gives no temporary administrator yet: $reason"
  sleep "${WAIT_STEP_SECONDS:-15}"
done
id="$(jq -er .id <<<"$made")"

# Red Hat signs the certificate after a moment. Only its status is ever shown.
certificate_there() {
  red_hat "/$id" >"$work/credential" || {
    jq -r '.reason // empty' "$work/credential" 2>/dev/null
    return 1
  }
  jq -ej '.kubeconfig // "" | select(. != "")' "$work/credential" >"$work/kubeconfig" && return
  jq -r '"its status is " + (.status // "unknown")' "$work/credential"
  # Red Hat signs none after these, so waiting on would only cost time.
  jq -e '.status | IN("failed", "expired", "revoked")' "$work/credential" >/dev/null
}
wait_until "${FIRST_ADMIN_WAIT_SECONDS:-600}" "Red Hat's word on the temporary administrator's certificate" certificate_there
[[ -s "$work/kubeconfig" ]] ||
  die "Red Hat signed no certificate, $(jq -r '"its status is " + .status' "$work/credential"); plan and apply once more for another one"

# Whoever holds the certificate is administrator until it ends, so an end that is not the one asked for stops here.
jq -e --argjson asked "$request" 'def seconds: sub("[.][0-9]+"; "") | fromdateiso8601;
  (.expiration_timestamp | seconds) <= ($asked.expiration_timestamp | seconds) + 300' "$work/credential" >/dev/null 2>&1 ||
  die "Red Hat's temporary administrator $id does not end when it should, but at $(jq -r '.expiration_timestamp // "an hour that Red Hat did not name"' "$work/credential"). It was not stored. End it: rosa revoke break-glass-credentials -c $CLUSTER"

jq -n --argjson wanted "$wanted" --rawfile file "$work/kubeconfig" '$wanted + {first_kubeconfig: $file}' >"$work/secret.json"
aws secretsmanager put-secret-value --region "$region" --secret-id "$secret" \
  --secret-string "file://$work/secret.json" --no-cli-pager >/dev/null || die "AWS did not take the certificate; plan and apply once more for another one"
echo "Stored the temporary administrator $id for the first bootstrap of $CLUSTER. It ends at" \
  "$(jq -r .expiration_timestamp "$work/credential")."
