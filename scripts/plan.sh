#!/usr/bin/env bash
# Purpose: make one plan, check it, and save it in the state bucket under its checksum. Nothing
# in the cluster or the account is changed.
# Common failure: reviewing the plan text of one run and then applying a fresh plan from another.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh" "$@"
need terraform jq aws curl

# The plan gate's two limits: the largest number of workers, and the instance types that a cluster may use.
# To allow more, change them here, together with the tests in tests/lifecycle/. The variables MAX_WORKERS and
# ALLOWED_INSTANCE_TYPES can only lower them. A value in the wrong form stops the run, because the gate could
# otherwise let every plan pass.
approved_max=6
approved_types=m7i.xlarge
max_workers="${MAX_WORKERS:-$approved_max}"
allowed_types="${ALLOWED_INSTANCE_TYPES:-$approved_types}"
[[ "$max_workers" =~ ^(0|[1-9][0-9]{0,2})$ ]] || die "MAX_WORKERS must be a whole number"
(( max_workers <= approved_max )) || die "MAX_WORKERS cannot exceed $approved_max"
[[ "$allowed_types" =~ ^[a-z0-9.-]+(,[a-z0-9.-]+)*$ ]] ||
  die "ALLOWED_INSTANCE_TYPES must be instance types separated by commas"
IFS=, read -r -a requested_types <<<"$allowed_types"
for type in "${requested_types[@]}"; do
  [[ ",$approved_types," == *",$type,"* ]] || die "ALLOWED_INSTANCE_TYPES must be a subset of $approved_types"
done

commit="$(source_commit)"
require_newest_commit
require_committed_files "$commit"
red_hat_sign_in RED_HAT_PLAN_SECRET_ID
tf_init

# The plan file holds secrets in clear text. It lives in a folder of this run only, which is
# removed when the script ends, however it ends.
umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
rm -rf "$PLAN_DIR"
mkdir -p "$PLAN_DIR"

tf plan -input=false -lock-timeout=5m -var-file="$VAR_FILE" -out="$work/tfplan"

# The JSON form of a plan shows secrets in clear text, so it goes straight into the gate
# and is never written to disk or to the log.
tf show -json "$work/tfplan" |
  jq -r --argjson max_workers "$max_workers" --arg allowed_types "$allowed_types" \
    -f "$ROOT/scripts/plan-gate.jq" >"$PLAN_DIR/gate.txt"
cat "$PLAN_DIR/gate.txt"

if grep -q '^Refused: ' "$PLAN_DIR/gate.txt"; then
  die "the plan was refused and was not kept"
fi
# The gate ends its report with a line that begins with "Plan: ". If this line is missing, the gate did not read
# the plan, so the plan is not kept.
grep -q '^Plan: ' "$PLAN_DIR/gate.txt" || die "the gate said nothing about this plan, so the plan was not kept"

no_second_cluster "$work/tfplan" kept

# Only a job that holds the plan role can write here, and only the deploy role can read it back.
checksum="$(sha256 "$work/tfplan")"
printf '%s\n' "$commit" >"$work/commit.txt"
location="$(plan_place "$checksum")"
s3_copy "$work/commit.txt" "$location/commit.txt"
s3_copy "$work/tfplan" "$location/tfplan"

printf '%s\n' "$checksum" >"$PLAN_DIR/tfplan.sha256"
echo "Plan saved for $CLUSTER in the state bucket. SHA-256: $checksum"

# Terraform does not read this file, and bootstrap does so only beside a cluster that already costs money.
application="clusters/$CLUSTER/root-application.yaml"
if grep -q '<url-of-this-repository>' "$ROOT/$application" 2>/dev/null; then
  echo "Before you release the apply: put this repository's address into $application. Bootstrap stops without it."
fi
if ! grep -Eq "^[[:space:]]*path:[[:space:]]*clusters/$CLUSTER/" "$ROOT/$application" 2>/dev/null; then
  echo "Before you release the apply: $application names no folder below clusters/$CLUSTER/. Is that what Argo CD should apply?"
fi
