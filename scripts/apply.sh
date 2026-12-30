#!/usr/bin/env bash
# Purpose: apply exactly the plan that was reviewed, or nothing.
# Common failure: an apply job that quietly makes a new plan of its own, which nobody has read.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh" "$@"
need terraform aws jq curl

require PLAN_SHA256 "the checksum that the plan job printed"
# The checksum becomes part of an object's name, so its form is checked before it is used.
[[ "$PLAN_SHA256" =~ ^[0-9a-f]{64}$ ]] || die "PLAN_SHA256 is not a SHA-256 checksum"
location="$(plan_place "$PLAN_SHA256")"
commit="$(source_commit)"
require_newest_commit
valid="${PLAN_VALID_MINUTES:-480}"
[[ "$valid" =~ ^[1-9][0-9]{0,4}$ ]] || die "PLAN_VALID_MINUTES is not a number of minutes"

umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# One call brings the plan and the time of the last upload of exactly these bytes.
stored="$(aws s3api get-object --region "$STATE_REGION" --bucket "$STATE_BUCKET" \
  --key "${location#"s3://$STATE_BUCKET/"}/tfplan" --query LastModified --output text "$work/tfplan")" ||
  die "the state bucket holds no plan with this checksum for $CLUSTER; compare it with the log of the plan job, and read the error of S3 above"
s3_copy "$location/commit.txt" "$work/commit.txt" ||
  die "the saved plan does not say which commit it was made from"

# The name of the object is not proof of its content, so the file itself is checked.
[[ "$(sha256 "$work/tfplan")" == "$PLAN_SHA256" ]] ||
  die "the saved plan is not the one that was reviewed: its checksum is different"
[[ "$(cat "$work/commit.txt")" == "$commit" ]] ||
  die "this plan was made from another commit than the one this run holds; make a new plan"

red_hat_sign_in RED_HAT_DEPLOY_SECRET_ID
tf_init

# The plan job has asked this too, but that can be hours ago.
no_second_cluster "$work/tfplan" applied

# If no runner is free, a released job can begin hours later, when nobody watches it. So the age of the plan is
# checked here, right before the change.
age="$(jq -nre --arg stored "$stored" 'now - ($stored | sub("[.][0-9]+"; "") | sub("[+]00:00$"; "Z") | fromdateiso8601) | floor')" ||
  die "AWS named a time that this script cannot read: $stored"
((age >= -300)) || die "this runner's clock is more than five minutes behind the time at which AWS stored the plan; correct its clock, then start this job again"
left=$((valid * 60 - age))
((left >= 0)) || die "this plan is $((age / 60)) minutes old, and it may be used for $valid; make a new plan"
# Another run may hold the state's lock. This one waits for it, but not beyond the time that the plan has left.
((left < 300)) || left=300
# A plan for a new cluster does not wait: the run that holds the lock may be creating this cluster just now, and if that run is
# cut off, the state does not say so. Start the job again later, and Red Hat is asked again too.
[[ "$(new_clusters "$work/tfplan")" == 0 ]] || left=0

# Print this before anything changes, so that the checksum is in the log even if the apply fails halfway.
echo "Applying the reviewed plan with the checksum $PLAN_SHA256 for $CLUSTER."

# Terraform takes a saved plan as already approved, and refuses one that was made
# against an older state. A plan is used once.
tf apply -input=false -lock-timeout="${left}s" "$work/tfplan"

# S3 also deletes old plans, after one to two days. So a failed removal here prints a note and does not fail the job.
aws s3 rm --only-show-errors --region "$STATE_REGION" "$location/tfplan" ||
  echo "Note: the used plan could not be removed from the state bucket. The bucket removes it after one to two days."
aws s3 rm --only-show-errors --region "$STATE_REGION" "$location/commit.txt" || true
echo "Applied the reviewed plan for $CLUSTER."

# Only a cluster whose file sets sign_in needs this; for every other one it does nothing.
"$ROOT/scripts/first-admin.sh" "$@"
