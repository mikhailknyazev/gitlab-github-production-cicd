#!/usr/bin/env bash
# Purpose: prove that scripts/remove-setup.sh removes one setup and nothing of another one in the same AWS account.
# The stand-ins keep a small AWS account and a GitLab project in files, with two setups in them, "test" and "prod". Each
# case removes a part of "test", with right and wrong names, in the right and the wrong folder, and with every question
# to AWS, Terraform, GitLab and Red Hat refused once.
# No cloud, no credentials.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export CLOUD="$work/cloud" HOME="$work/person"
real_path="$PATH"
cp -R tests/remove-setup/stubs "$work/stubs" && mkdir "$HOME" || exit 1
# shellcheck disable=SC2016 # the stand-ins expand them, not this script
printf '#!/bin/sh\necho "sleep $*" >>"$CLOUD/calls"\n' >"$work/stubs/sleep"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ -n "$ORIGIN" ] && echo "$ORIGIN"\n' >"$work/stubs/git"
chmod +x "$work/stubs/sleep" "$work/stubs/git"
who=git # the user name in every SSH address

names() { # names <setup>: ~/cluster-setup.env and the token
  cat >"$HOME/cluster-setup.env" <<NAMES
export AWS_REGION=us-stub-1 STATE_BUCKET=$1-state PLAN_SECRET=$1-plan-account DEPLOY_SECRET=$1-deploy-account ROLE_SET=$1
export GITLAB_HOST=gitlab.stub.invalid GITLAB_GROUP=group/inner GITLAB_PROJECT=project
[ $1 = test ] || export GITLAB_PROJECT=$1
NAMES
  echo 'PRIVATE-TOKEN: stub-person-token' >"$HOME/.gitlab-header"
}
folder() { # folder <setup>: the working folder in which a person made it
  local d="$work/$1" project=project
  [[ "$1" == test ]] || project="$1"
  rm -rf "$d" && mkdir -p "$d/terraform/pipeline-trust" "$d/terraform/cost-guard" "$d/terraform/state-bucket" "$d/admin/forge-provider"
  cp -R scripts "$d/scripts"
  cat >"$d/terraform/pipeline-trust/trust.tfvars" <<VARS
name                = "$1"
region              = "us-stub-1"
cluster_names       = ["demo", "demo-public"]
state_bucket        = "$1-state"
account_role_prefix = "ManagedOpenShift"

red_hat_plan_secret_name   = "$1-plan-account" # a comment
red_hat_deploy_secret_name = "$1-deploy-account"

gitlab = {
  host    = "gitlab.stub.invalid"
  subject = "project_path:group/inner/$project:ref_type:branch:ref:main:ref_protected:true"
}
VARS
  cp terraform/state-bucket/main.tf "$d/terraform/state-bucket/main.tf"
  printf 'resource "aws_iam_openid_connect_provider" "gitlab" {\n  lifecycle {\n    prevent_destroy = true # why\n  }\n}\n' >"$d/admin/forge-provider/main.tf"
  jq -n --arg b "$1-state" '{resources: [{mode: "managed", type: "aws_s3_bucket", instances: [{attributes: {bucket: $b}}]}]}' >"$d/terraform/state-bucket/terraform.tfstate"
  jq -n '{resources: [{mode: "managed", type: "aws_sns_topic", instances: [{attributes: {arn: "arn:aws:sns:us-east-1:000000:aws-bill-above-limit"}}]}]}' \
    >"$d/terraform/cost-guard/terraform.tfstate"
}
role_state() { # role_state <setup> [<provider that this set made>]: what Terraform's state of the roles holds
  jq -n --arg set "$1" --arg provider "${2:-}" '{resources: ([{mode: "data", type: "aws_iam_openid_connect_provider", instances: [{attributes: {arn: "else"}}]},
    {mode: "managed", type: "aws_iam_role", instances: ["plan", "deploy", "access"] | map({attributes: {name: "\($set)-\(.)", arn: "arn:aws:iam::000000:role/\($set)-\(.)", unique_id: "id-of-\($set)-\(.)"}})}]
    + if $provider == "" then [] else [{mode: "managed", type: "aws_iam_openid_connect_provider", instances: [{attributes: {arn: $provider}}]}] end)}'
}
provider=arn:aws:iam::000000:oidc-provider/gitlab.stub.invalid
account_with() { # account_with <all | roles-gone>: both setups; "roles-gone" is the account after the part "roles" of test
  local set role n
  rm -rf "$CLOUD" && mkdir -p "$CLOUD/objects/clusters/demo" "$CLOUD/objects/admin/pipeline-trust" "$CLOUD/secrets" "$CLOUD/runners"
  touch "$CLOUD/history" "$CLOUD/roles" "$CLOUD/audiences" "$CLOUD/may-read" "$CLOUD/calls"
  for set in test prod; do
    for role in plan deploy access; do
      echo "urn:$set:$role" >>"$CLOUD/audiences"
      if [[ "$set" == prod || "$1" != roles-gone ]]; then
        echo "$set-$role sts:AssumeRoleWithWebIdentity $provider urn:$set:$role" >>"$CLOUD/roles"
        echo "$set-$role $set-$role-account" >>"$CLOUD/may-read"
      fi
      jq -n --arg set "$set" --arg name "$set-$role-account" '{ARN: "arn:aws:secretsmanager:us-stub-1:000000:secret:\($name)", Tags: [{Key: "state-bucket", Value: ($set + "-state")}]}' \
        >"$CLOUD/secrets/$set-$role-account"
    done
  done
  echo "somebody-else ec2.amazonaws.com" >>"$CLOUD/roles"
  echo 000000 >"$CLOUD/account" && echo test-state >"$CLOUD/bucket"
  echo '{"resources":[]}' | tee "$CLOUD/objects/clusters/demo/terraform.tfstate" >"$CLOUD/objects/admin/pipeline-trust/test.tfstate"
  echo "a report" >"$CLOUD/objects/notes.txt"
  for ((n = 0; n < 2500; n++)); do echo "version-$n"; done >"$CLOUD/versions"
  if [[ "$1" == roles-gone ]]; then echo '{"resources":[]}'; else role_state test; fi >"$CLOUD/state-pipeline-trust"
  jq -n --arg arn "$provider" '{resources: [{mode: "managed", type: "aws_iam_openid_connect_provider", instances: [{attributes: {arn: $arn}}]}]}' >"$CLOUD/state-forge-provider"
  n=0
  for role in check lifecycle cluster-access "somebody else"; do
    n=$((n + 1)) && jq -n --argjson id "$n" --arg d "$role" '{id: $id, description: $d, paused: true}' >"$CLOUD/runners/$n"
  done
}
other_setup() { # other_setup <bucket> <set> [<cluster> <ID>]: the bucket of another setup, with the states of its roles and of a cluster
  mkdir -p "$CLOUD/others/$1/admin/pipeline-trust" "$CLOUD/others/$1/clusters/${3:-billing}"
  role_state "$2" >"$CLOUD/others/$1/admin/pipeline-trust/$2.tfstate"
  jq -n --arg id "${4:-stubid}" '{resources: [{mode: "managed", type: "rhcs_cluster_rosa_hcp", instances: [{attributes: {id: $id}}]}]}' \
    >"$CLOUD/others/$1/clusters/${3:-billing}/terraform.tfstate"
}
for how in all roles-gone; do account_with "$how" && mv "$CLOUD" "$work/account-$how"; done
fresh() { # fresh [roles-gone]: a new copy of this account. With PAUSED=false, the runners take jobs.
  rm -rf "$CLOUD" && cp -R "$work/account-${1:-all}" "$CLOUD"
  other_setup prod-state prod
  if [[ "${PAUSED:-}" == false ]]; then sed -i.old 's/true/false/' "$CLOUD"/runners/[1-4] && rm "$CLOUD"/runners/*.old; fi
}

failed=0
say() { if [[ "$1" == ok ]]; then echo "ok    $2"; else echo "WRONG $2" && failed=1 && sed 's/^/        /' "$work/out.txt"; fi; }
# What a call can remove or change. "Nothing" is the answer to every refusal.
removing=' apply\|delete-secret\|delete-objects\|remove-client-id\|DELETE\|--request PUT'
remove() { # remove <wanted exit status> <case> <words of the script...>, in the folder $FOLDER, with the answer $ANSWER
  local wanted="$1" description="$2" got
  shift 2
  : >"$CLOUD/calls"
  printf '%s\n' "${ANSWER-test}" |
    PATH="$work/stubs:$real_path" ORIGIN="${ORIGIN-https://gitlab.stub.invalid/group/inner/project.git}" \
      "$work/${FOLDER:-test}/scripts/remove-setup.sh" "$@" >"$work/out.txt" 2>&1
  got=$?
  if grep -q 'stub-person-token\|stub-secret-value\|stub-red-hat-token' "$work/out.txt" "$CLOUD/calls"; then got="a secret was shown"; fi
  if [[ "$got" == "$wanted" ]]; then say ok "$description"; else say wrong "$description: exit $got, wanted $wanted"; fi
}
refused() { # refused <case> <words that the message holds> <words of the script...>: exit 1, a reason, and nothing removed
  local description="$1" reason="$2"
  shift 2
  remove 1 "$description" "$@"
  if grep -q "^Stopped: .*$reason" "$work/out.txt" && ! grep -q -- "$removing" "$CLOUD/calls"; then say ok "  it says why, and nothing was removed"; else
    say wrong "  $description: no reason \"$reason\", or something was removed: $(grep -- "$removing" "$CLOUD/calls" | head -3)"
  fi
}
fact() { # fact <description> <command...>: about the case that has just run
  local description="$1"
  shift
  if "$@" >/dev/null 2>&1; then say ok "  $description"; else say wrong "  $description"; fi
}
# shellcheck disable=SC2317,SC2329 # "fact" calls it
in_calls() { grep -q -- "$1" "$CLOUD/calls"; }
# shellcheck disable=SC2317,SC2329 # "fact" calls it
not_in_calls() { ! in_calls "$1"; }
# shellcheck disable=SC2317,SC2329 # "fact" calls it
told() { grep -q -- "$1" "$work/out.txt"; }
# shellcheck disable=SC2317,SC2329 # "fact" calls it
prod_stands() { # every role, audience and secret of prod
  [[ "$(grep -c '^prod-' "$CLOUD/roles") $(grep -c '^urn:prod:' "$CLOUD/audiences")" == "3 3" ]] && ! grep -q DeletedDate "$CLOUD"/secrets/prod-*
}
every_refusal() { # every_refusal <part> <what fresh gets>, then on stdin "<part of a call> | <what the message says>"
  local part="$1" how="$2" call reason
  while IFS='|' read -r call reason; do
    fresh ${how:+"$how"}
    REFUSE="${call% }" refused "$part: no answer to \"${call% }\"" "${reason# }" "$part" </dev/null
  done
}
halfway() { # halfway <case> <what the message holds> <part>: a removal has begun, and the next command fails
  remove 1 "$1" "$3"
  fact "it says so" told "^Stopped: .*$2"
}
# shellcheck disable=SC2317,SC2329 # "fact" calls it
guard_stands() { grep -q 'prevent_destroy = true' "$work/test/$1/main.tf"; }
parts="pause roles alarm audiences provider bucket secrets runners"

names test && folder test && folder prod
# ---- One setup: names, folder and account ----
fresh
refused "no part" "give one part"
refused "a part that does not exist" "give one part" everything
refused "a cluster's name for a part that takes none" "only pause, roles, bucket and secrets take names" alarm demo
rm "$HOME/cluster-setup.env" && refused "no names" "there is no ~/cluster-setup.env" roles
fact "nobody was asked" test ! -s "$CLOUD/calls"
for part in $parts; do
  names prod && refused "$part: production's names in the folder of test" "These are two setups" "$part"
  fact "nobody was asked" test ! -s "$CLOUD/calls"
  names test && FOLDER=prod refused "$part: test's names in the folder of production" "These are two setups" "$part"
  fact "nobody was asked" test ! -s "$CLOUD/calls"
done
while read -r name old new; do # one single name of another setup, among right ones
  sed "s/$name=$old/$name=$new/" "$HOME/cluster-setup.env" >"$work/env" && cp "$work/env" "$HOME/cluster-setup.env"
  # Without the address of a project, only the comparison of the names can find it.
  ORIGIN="" refused "one wrong name: $name" "Nothing was changed" secrets
  fact "nobody was asked" test ! -s "$CLOUD/calls"
  names test
done <<'NAMES'
ROLE_SET test prod
AWS_REGION us-stub-1 us-stub-2
STATE_BUCKET test-state prod-state
PLAN_SECRET test-plan-account prod-plan-account
DEPLOY_SECRET test-deploy-account prod-deploy-account
GITLAB_HOST gitlab.stub.invalid gitlab.other.invalid
GITLAB_GROUP group.inner group
GITLAB_PROJECT project project-2
NAMES
for origin in https://gitlab.stub.invalid/group/production.git https://gitlab.stub.invalid/other/group/inner/project.git \
  https://gitlab.other.invalid/group/inner/project.git https://gitlab.stub.invalid/group/inner/project-2.git \
  "ssh://${who}@gitlab.stub.invalid:2222/outer/group/inner/project.git" "${who}@gitlab.stub.invalid:2outer/group/inner/project.git" \
  https://xgitlab.stub.invalid/group/inner/project.git https://other.invalid/gitlab.stub.invalid/group/inner/project.git; do
  ORIGIN="$origin" refused "the folder belongs to $origin" "names group/inner/project on gitlab.stub.invalid" roles
done
ORIGIN="" refused "pause: the folder has no project" "no address of a GitLab project" pause
echo 111111 >"$CLOUD/account"
for part in roles alarm audiences provider bucket secrets; do refused "$part: signed in to another AWS account" "as one of the account 111111" "$part"; done
mv "$work/test/terraform/pipeline-trust/trust.tfvars" "$work/trust" && fresh
refused "a new copy of the example" "this folder has no setup" secrets
mv "$work/trust" "$work/test/terraform/pipeline-trust/trust.tfvars"
# This stand-in differs from the real jq in one point, like jq 1.6: no answer at all is a success.
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[[ "$*" == "-e ." ]] || exec %q "$@"\n' "$(type -P jq)" >"$work/stubs/jq" && chmod +x "$work/stubs/jq"
refused "a jq that is too old" "jq 1.7 or newer" pause
rm "$work/stubs/jq"

# ---- pause ----
demo() { echo "$1" >"$CLOUD/objects/clusters/demo/terraform.tfstate"; }
list() { # list <cluster> [<who created it>]: Red Hat's list with this one cluster
  jq -nc --arg name "$1" --arg creator "${2:-arn:aws:iam::000000:role/prod-deploy}" \
    '{total: 1, items: [{name: $name, id: "stubid", state: "installing", properties: {rosa_creator_arn: $creator}}]}'
}
# A plan that also removes this: strange <type> <attributes>
strange() { jq -nc --arg type "$1" --argjson before "$2" '[{type: $type, mode: "managed", change: {actions: ["delete"], before: $before}}]'; }
export PAUSED=false
for origin in "https://${who}@gitlab.stub.invalid/group/inner/project.git" "ssh://${who}@gitlab.stub.invalid:2222/group/inner/project.git" \
  "${who}@gitlab.stub.invalid:group/inner/project.git" https://gitlab.stub.invalid/group/inner/project; do
  fresh && ORIGIN="$origin" remove 0 "pause: the same project as $origin" pause
done
fact "after the jobs, Red Hat was asked for ten more minutes" test "$(grep -c 'search=product.id' "$CLOUD/calls") $(grep -c '^sleep 60$' "$CLOUD/calls")" = "12 10"
fact "the three runners were paused, and nobody else's" test "$(grep -c 'runners/[123] --request PUT' "$CLOUD/calls") $(grep -c -- '--request' "$CLOUD/calls")" = "3 3"
fact "both tags were asked for" test "$(grep -c 'paused=false&tag_list=' "$CLOUD/calls")" = 2
fresh && RED_HAT="$(list demo)" refused "pause: only Red Hat knows a cluster" "a cluster still stands" pause
fact "the log names it" told '^Red Hat lists the cluster demo with the ID stubid. Its state is installing, and its creator is arn:'
# Another setup's cluster stays only if its bucket holds the state of the roles that created it, and the state of this cluster.
fresh && RED_HAT="$(list billing)" remove 0 "pause: another setup's cluster, proven by its bucket" pause payroll@prod-state billing@prod-state
fact "the next command holds the names too" told 'roles payroll@prod-state billing@prod-state$'
unproven() { # unproven <case> <who created the cluster> [<bucket>], in the account as it is
  RED_HAT="$(list billing "$2")" refused "pause: $1" "a cluster still stands" pause "billing@${3:-prod-state}"
  fact "the log says that the proof is missing" told '^The bucket that you gave with billing does not prove'
}
iam=arn:aws:iam::000000:role
fresh && echo "old-deploy urn:old:deploy" >>"$CLOUD/roles" && unproven "an old role of this setup still stands, and no state holds it" "$iam/old-deploy"
other_setup prod-state old && sed -i.old 's/"managed"/"data"/' "$CLOUD/others/prod-state/admin/pipeline-trust/old.tfstate" && unproven "their state only reads the role" "$iam/old-deploy"
role_state older >"$CLOUD/others/prod-state/admin/pipeline-trust/old.tfstate" && unproven "their state holds other roles" "$iam/old-deploy"
fresh && other_setup old-state test && unproven "this setup's own role, and an old copy of its states" "$iam/test-deploy" old-state
fresh && other_setup old-state old && unproven "their role is gone" "$iam/old-deploy" old-state
fresh && echo '{"arn":"'"$iam"'/x/prod-deploy","unique_id":"id-of-prod-deploy"}' >"$CLOUD/live" && unproven "their role stands under another path now" "$iam/prod-deploy"
fresh && echo '{"arn":"'"$iam"'/prod-deploy","unique_id":"id-of-another"}' >"$CLOUD/live" && unproven "somebody deleted their role and made it again" "$iam/prod-deploy"
fresh && sed -i.old 's#role/prod-deploy#role/x/prod-deploy#' "$CLOUD/others/prod-state/admin/pipeline-trust/prod.tfstate" && unproven "their state has another ARN for their role" "$iam/prod-deploy"
fresh && echo null >"$CLOUD/live" && unproven "AWS says nothing about their role" "$iam/prod-deploy"
fresh && other_setup prod-state prod billing another-id && unproven "their state holds another cluster" "$iam/prod-deploy"
fresh && rm "$CLOUD/others/prod-state/clusters/billing/terraform.tfstate" && unproven "their bucket has no state for it" "$iam/prod-deploy"
fresh && echo '{"resources":[]}' >"$CLOUD/others/prod-state/clusters/billing/terraform.tfstate" && unproven "their state for it is empty" "$iam/prod-deploy"
fresh && sed -i.old 's/rhcs_cluster_rosa_hcp/rhcs_something/' "$CLOUD/others/prod-state/clusters/billing/terraform.tfstate" && unproven "only something else in their state has its ID" "$iam/prod-deploy"
fresh && echo "prod-admin urn" >>"$CLOUD/roles" && sed -i.old 's/prod-deploy/prod-admin/g' "$CLOUD/others/prod-state/admin/pipeline-trust/prod.tfstate" && unproven "no deploy role created it" "$iam/prod-admin"
for creator in "$iam/x/prod-deploy" arn:aws:iam::222222:role/prod-deploy arn:aws:sts::000000:assumed-role/prod-deploy/job-7 unknown; do
  fresh && unproven "its creator is $creator" "$creator"
done
fact "the log names the creator" told '^Red Hat lists the cluster billing with the ID stubid. Its state is installing, and its creator is unknown$'
for call in get-role "get-object --bucket prod-state --key admin" "get-object --bucket prod-state --key clusters"; do
  fresh && REFUSE="$call" unproven "AWS refuses $call" "$iam/prod-deploy"
done
fresh && mkdir -p "$CLOUD/others/test-state" && cp -R "$CLOUD/others/prod-state/." "$CLOUD/others/test-state" && unproven "the bucket is this setup's own" "$iam/prod-deploy" test-state
fresh && RED_HAT='{"total":1,"items":[{"name":"billing","id":"stubid"}]}' refused "pause: Red Hat does not know the creator" "a cluster still stands" pause billing@prod-state
fresh && RED_HAT="$(list billing)" refused "pause: nobody named it" "a cluster still stands" pause
fact "AWS was not asked about its creator" not_in_calls get-role
for word in billing billing@ @prod-state 'billing@prod-state*' 'a b@prod-state'; do refused "pause: the word '$word'" "give a cluster of another setup as" pause "$word"; done
RED_HAT="$(list demo)" refused "pause: a cluster of this setup is not another setup's" "is a cluster of this setup" pause demo@prod-state
for answer in '' null '[]' 'no list' '{"total":2,"items":[]}' '{"items":[]}'; do
  RED_HAT="$answer" refused "pause: Red Hat's answer is '$answer'" "could not be read" pause
done
demo '{"resources":[{}]}' && refused "pause: a cluster still stands" "a cluster still stands" pause
demo 'not a state' && refused "pause: a state that is not readable" "could not be read" pause
# After a create that failed, somebody has taken the own cluster's name out of trust.tfvars.
for part in pause roles bucket secrets; do
  fresh && echo clusters/lost/terraform.tfstate >"$CLOUD/history"
  RED_HAT="$(list lost)" refused "$part: an own cluster that trust.tfvars no longer names" "has worked on the cluster lost" "$part" lost@prod-state
  fresh && mkdir "$CLOUD/objects/clusters/lost" && echo '{"resources":[]}' >"$CLOUD/objects/clusters/lost/terraform.tfstate"
  RED_HAT="$(list lost)" refused "$part: the same, and its empty state is still there" "has worked on the cluster lost" "$part" lost@prod-state
  fresh && REFUSE="--prefix clusters/billing/" refused "$part: AWS does not say whether it was an own cluster" "or AWS did not answer" "$part" billing@prod-state
done
fresh && RED_HAT="$(list billing)" refused "pause: half of its name is not its name" "a cluster still stands" pause bill@prod-state
every_refusal pause "" <<'CALLS'
get-caller-identity | AWS did not say in which account
head-bucket | as one of the account
list-objects-v2 | could not be read
s3 cp | could not be read
get-secret-value | could not be read
sso.redhat.com | could not be read
clusters_mgmt | could not be read
type=project_type |
CALLS
fresh && REFUSE=runners/2 remove 1 "pause: one runner is not paused" pause
fresh && OTHER_RUNNERS='[{"id":9}]' remove 1 "pause: another runner has the tag" pause
for call in tag_list=cluster-access tag_list=lifecycle "jobs?"; do fresh && REFUSE="$call" remove 1 "pause: no answer to $call" pause; done
fresh && OPEN_JOBS='[{"id":5}]' remove 1 "pause: a job still runs or waits" pause
fresh && LAST_JOB_CREATES=true remove 1 "pause: the last job has created a cluster" pause
fact "that was said" told 'the last job has created something'
fresh && LATE="$(list demo)" remove 1 "pause: Red Hat lists the last job's cluster a little later" pause
fact "that was said" told 'the last job has created something'
unset PAUSED

# ---- roles ----
fresh && remove 0 "roles: the roles of test" roles
fact "they are gone, and production's stand" test "$(cut -d' ' -f1 "$CLOUD/roles" | paste -s -)" = "$(printf 'prod-plan\tprod-deploy\tprod-access\tsomebody-else')"
fact "the state of this set was opened" in_calls 'init .*-reconfigure .*bucket=test-state .*key=admin/pipeline-trust/test.tfstate'
remove 0 "roles: once more" roles
fact "nothing was left to do" told 'gone already'
fresh && RED_HAT="$(list billing)" remove 0 "roles: another setup's cluster, proven by its bucket" roles billing@prod-state
fresh && ORIGIN="" remove 0 "roles: no project was made yet" roles
fresh && RED_HAT="$(list demo)" refused "roles: a cluster stands" "a cluster still stands" roles
fresh && OTHER_RUNNERS='[{"id":2}]' refused "roles: the runners are not paused" "another runner can take" roles
fresh && OPEN_JOBS='[{"id":5}]' refused "roles: a job runs" "a job still runs" roles
every_refusal roles "" <<'CALLS'
get-caller-identity | AWS did not say in which account
head-bucket | as one of the account
list-objects-v2 | could not be read
s3 cp | could not be read
get-secret-value | could not be read
sso.redhat.com | could not be read
clusters_mgmt | could not be read
tag_list=lifecycle |
jobs? |
 init  | could not open the state
 state pull | cannot be read
 plan | could not plan
 show | could not plan
CALLS
# A refused "init" leaves the folder at the state for which it was used last.
fresh && role_state prod >"$CLOUD/state-pipeline-trust" && refused "roles: the state holds production's roles" "not of this setup: aws_iam_role arn:aws:iam::000000:role/prod-plan" roles
fresh && role_state test arn:aws:iam::222222:oidc-provider/gitlab.stub.invalid >"$CLOUD/state-pipeline-trust" &&
  refused "roles: the state holds a provider of another account" "not of this setup: aws_iam_openid_connect_provider" roles
fresh && role_state test "${provider}x" >"$CLOUD/state-pipeline-trust" && refused "roles: the state holds the provider of another GitLab" "not of this setup" roles
fresh && role_state test "$provider" >"$CLOUD/state-pipeline-trust" && refused "roles: production signs in through this set's provider" "urn:prod:plan" roles
REFUSE=get-open-id-connect-provider refused "roles: AWS does not say who signs in through it" "did not say who signs in" roles
grep '^urn:test:' "$CLOUD/audiences" >"$work/own" && cp "$work/own" "$CLOUD/audiences" && remove 0 "roles: the provider serves this set only" roles
fresh && echo '{"resources":[]}' >"$CLOUD/state-pipeline-trust" && refused "roles: they stand, and this state does not hold them" "but these roles stand" roles
echo '{"resources":[{"mode":"managed","type":"aws_iam_role"}]}' >"$CLOUD/state-pipeline-trust" && refused "roles: a state in another form" "could not plan" roles
for edit in '.format_version = "2.0"' '.complete = false' '.errored = true' 'del(.complete)' 'del(.resource_changes)' '.resource_changes = null' \
  '.resource_changes = {}' '.resource_changes = []' '.resource_changes |= {one: .[0]}' '.resource_changes[0].change.actions = ["delete", "create"]'; do
  fresh && PLAN_EDIT="$edit" refused "roles: a plan that says too little or more than a removal, $edit" "could not plan" roles
done
fresh && grep -v '^test-' "$CLOUD/roles" >"$work/others" && cp "$work/others" "$CLOUD/roles"
ALL_GONE=true remove 0 "roles: somebody has deleted them by hand, and the state still holds them" roles
fact "it says so" told "deleted already, so the next step only empties Terraform's state"
fact "the state is empty now" test "$(jq -c .resources "$CLOUD/state-pipeline-trust")" = "[]"
fresh && ANSWER=yes refused "roles: the person does not agree" "you did not type test" roles
while IFS='|' read -r type before; do
  fresh && FOREIGN_PLAN="$(strange "$type" "$before")" refused "roles: the plan also holds $type $before" "not of this setup: $type" roles
done <<'PLANS'
aws_iam_role|{"name":"prod-plan","arn":"arn:aws:iam::000000:role/prod-plan"}
aws_iam_role|{"name":"test-plan","arn":"arn:aws:iam::222222:role/test-plan"}
aws_iam_role_policy|{"name":"read","role":"prod-plan","id":"prod-plan:read"}
aws_iam_policy|{"name":"prod-policy","arn":"arn:aws:iam::000000:policy/prod-policy"}
aws_iam_role_policy_attachment|{"role":"test-plan","policy_arn":"arn:aws:iam::aws:policy/ReadOnlyAccess"}
PLANS
fresh && FOREIGN_PLAN="$(strange aws_iam_role_policy '{"name":"read","role":"test-plan"}')" remove 0 "roles: a policy of an own role goes too" roles
fresh && FOREIGN_PLAN='[{"type":"aws_iam_role","mode":"managed","change":{"actions":["update"],"before":{}}}]' refused "roles: the plan does more than remove" "could not plan" roles
fresh && FOREIGN_PLAN="$(strange aws_iam_role '{"name":"test-plan"}')" refused "roles: a role without an ARN in the plan" "is not readable" roles
fresh && REFUSE=" apply " halfway "roles: Terraform refuses the saved plan" "did not remove everything" roles
fresh && LEAVES_ALL=true halfway "roles: Terraform leaves them" "these roles still stand" roles

# ---- alarm ----
none_of_prod() { grep -v '^prod-' "$CLOUD/roles" >"$work/roles" && cp "$work/roles" "$CLOUD/roles"; }
fresh roles-gone && refused "alarm: another setup is in the account" "prod-plan" alarm
none_of_prod && remove 0 "alarm: nobody else needs it" alarm
fact "the people who get its mail were named" told 'bill-readers'
for call in list-roles list-subscriptions " init " " plan " " show "; do fresh roles-gone && none_of_prod && REFUSE="$call" refused "alarm: no answer to $call" "" alarm; done
fresh roles-gone && none_of_prod && ANSWER=yes refused "alarm: the person does not agree" "you did not type test" alarm
fresh roles-gone && none_of_prod && REFUSE=" apply " halfway "alarm: Terraform does not remove it" "the alarm still stands" alarm
while IFS='|' read -r type before; do
  fresh roles-gone && none_of_prod && FOREIGN_PLAN="$(strange "$type" "$before")" refused "alarm: the plan also holds $type $before" "not of this setup: $type" alarm
done <<'PLANS'
aws_sns_topic|{"arn":"arn:aws:sns:us-east-1:000000:orders"}
aws_cloudwatch_metric_alarm|{"arn":"arn:aws:cloudwatch:us-east-1:000000:alarm:orders","alarm_actions":["arn:aws:sns:us-east-1:000000:aws-bill-above-limit"]}
aws_cloudwatch_metric_alarm|{"arn":"arn:aws:cloudwatch:eu-west-1:000000:alarm:aws-bill-above-limit"}
aws_budgets_budget|{"arn":"stub"}
PLANS
fresh roles-gone && none_of_prod && FOREIGN_PLAN="$(strange aws_cloudwatch_metric_alarm '{"arn":"arn:aws:cloudwatch:us-east-1:000000:alarm:aws-bill-above-limit"}')" \
  remove 0 "alarm: the alarm itself goes with its mail list" alarm
mv "$work/test/terraform/cost-guard/terraform.tfstate" "$work/alarm" && refused "alarm: somebody else made it" "did not make one" alarm
sed 's/000000/222222/' "$work/alarm" >"$work/test/terraform/cost-guard/terraform.tfstate" && refused "alarm: it is in another account" "another AWS account" alarm
cp "$work/alarm" "$work/test/terraform/cost-guard/terraform.tfstate"

# ---- secrets ----
fresh && refused "secrets: the own roles stand" "still need the secrets" secrets
fresh roles-gone && RED_HAT="$(list demo)" refused "secrets: the bucket stands, and Red Hat lists a cluster" "a cluster still stands" secrets
fresh roles-gone && RED_HAT="$(list billing)" remove 0 "secrets: another setup's cluster, proven by its bucket" secrets billing@prod-state
for list in "$(list demo)" no; do
  fresh roles-gone && rm "$CLOUD/bucket" && RED_HAT="$list" refused "secrets: the bucket is gone, and Red Hat lists a cluster or nothing" "a cluster still stands" secrets
done
fresh roles-gone && rm "$CLOUD/bucket" && remove 0 "secrets: the bucket is gone" secrets
fact "Red Hat was asked before" test "$(grep -n 'search=product.id' "$CLOUD/calls" | cut -d: -f1)" -lt "$(grep -n -m1 delete-secret "$CLOUD/calls" | cut -d: -f1)"
fresh roles-gone && REFUSE=head-bucket refused "secrets: AWS does not say whether the bucket stands" "does not show the state bucket" secrets
fresh roles-gone && remove 0 "secrets: both of test" secrets
fact "both are deleted" grep -q DeletedDate "$CLOUD/secrets/test-plan-account" "$CLOUD/secrets/test-deploy-account"
fact "exactly two" test "$(grep -c delete-secret "$CLOUD/calls")" = 2
fact "production stands whole" prod_stands
rm "$CLOUD/bucket" && remove 0 "secrets: once more" secrets
fact "nothing was deleted again" test "$(grep -c delete-secret "$CLOUD/calls")" = 0
fresh roles-gone && rm "$CLOUD/bucket" && REFUSE="delete-secret --secret-id test-deploy" remove 1 "secrets: AWS refuses the second one" secrets
remove 0 "secrets: the second one later" secrets
fact "only that one" test "$(grep -c delete-secret "$CLOUD/calls")" = 1
for account in plan deploy; do
  fresh roles-gone && echo "prod-plan test-$account-account" >>"$CLOUD/may-read"
  refused "secrets: a role of production reads the $account account" "may read a secret.*prod-plan" secrets
done
fresh roles-gone && cp "$CLOUD/secrets/prod-plan-account" "$CLOUD/secrets/test-deploy-account" && refused "secrets: production stored one of them" 'is "prod-state", not "test-state"' secrets
fresh roles-gone && echo '{"ARN":"stub"}' >"$CLOUD/secrets/test-plan-account" && refused "secrets: nobody knows who stored it" 'is "", not "test-state"' secrets
fresh roles-gone && SECRET_POLICY=true refused "secrets: others may read it through its own policy" "a policy of its own" secrets
fresh roles-gone && ANSWER=yes refused "secrets: the person does not agree" "you did not type test" secrets
every_refusal secrets roles-gone <<'CALLS'
sso.redhat.com | could not be read
clusters_mgmt | could not be read
list-roles |
list-roles --query Roles[?contains(to_string(AssumeRolePolicyDocument), 'sts:AssumeRoleWithWebIdentity | which roles there are
describe-secret | did not answer
describe-secret --secret-id test-deploy | did not answer
get-resource-policy | or AWS did not answer
simulate-principal-policy | did not answer for them
CALLS
fresh roles-gone && jq 'del(.ARN)' "$CLOUD/secrets/test-plan-account" >"$work/s" && cp "$work/s" "$CLOUD/secrets/test-plan-account" &&
  refused "secrets: an answer without the secret's ARN" "did not say which secret" secrets
echo 'gitops_repo_secret_name = "test-access-account"' >>"$work/test/terraform/pipeline-trust/trust.tfvars"
fresh roles-gone && remove 0 "secrets: Argo CD's one too" secrets
fact "exactly three" test "$(grep -c delete-secret "$CLOUD/calls")" = 3
folder test

# ---- audiences ----
fresh && refused "audiences: the own roles stand" "still accept the jobs" audiences
fresh roles-gone && remove 0 "audiences: the three of test" audiences
fact "production's are there" test "$(paste -s - <"$CLOUD/audiences")" = "$(printf 'urn:prod:plan\turn:prod:deploy\turn:prod:access')"
every_refusal audiences roles-gone <<'CALLS'
list-roles |
list-open-id-connect-providers | exactly one identity provider
CALLS
fresh roles-gone && REFUSE=urn:test:deploy halfway "audiences: AWS refuses the second one" "urn:test:deploy is still there" audiences

# ---- provider ----
fresh roles-gone && refused "provider: production signs in through it" "prod-plan" provider
none_of_prod && remove 0 "provider: no role is left" provider
fact "the guard stands again" guard_stands admin/forge-provider
for host in other.invalid xgitlab.stub.invalid gitlab.stub.invalid/more; do
  fresh roles-gone && none_of_prod && sed "s#gitlab.stub.invalid#$host#" "$CLOUD/state-forge-provider" >"$work/s" && cp "$work/s" "$CLOUD/state-forge-provider"
  refused "provider: the state holds the one for $host" "is not the provider for gitlab.stub.invalid" provider
done
fresh roles-gone && none_of_prod && FOREIGN_PLAN="$(strange aws_iam_role '{"arn":"arn:aws:iam::000000:role/more"}')" \
  refused "provider: the plan holds more" "not of this setup: aws_iam_role" provider
fresh roles-gone && none_of_prod && FOREIGN_PLAN="$(strange aws_iam_openid_connect_provider '{"arn":"arn:aws:iam::000000:oidc-provider/other.invalid"}')" \
  refused "provider: the plan holds a second one" "not of this setup: aws_iam_openid_connect_provider" provider
fresh roles-gone && none_of_prod && REFUSE=list-roles refused "provider: no answer to list-roles" "" provider
fresh roles-gone && none_of_prod && REFUSE=" state pull" refused "provider: no answer to state pull" "cannot be read" provider
for call in " plan " " show "; do fresh roles-gone && none_of_prod && REFUSE="$call" refused "provider: no answer to$call" "could not plan" provider; done
fresh roles-gone && none_of_prod && ANSWER=yes refused "provider: the person does not agree" "you did not type test" provider
fact "the guard stands again" guard_stands admin/forge-provider
fresh roles-gone && none_of_prod && REFUSE=" apply " halfway "provider: Terraform does not remove it" "the provider still stands" provider
fresh roles-gone && none_of_prod && sed 's/000000/222222/' "$CLOUD/state-forge-provider" >"$work/s" && cp "$work/s" "$CLOUD/state-forge-provider" &&
  refused "provider: it is in another account" "in the account 000000" provider
role_state test "$provider" >"$CLOUD/state-forge-provider" && refused "provider: the state holds more" "exactly one identity provider" provider
rm -r "$work/test/admin" && refused "provider: this folder has none" "does not hold the identity provider" provider
folder test

# ---- bucket ----
export ANSWER=test-state
fresh roles-gone && remove 0 "bucket: 2,500 versions and the bucket" bucket
fact "in three rounds" test "$(grep -c delete-objects "$CLOUD/calls")" = 3
fact "every one from this bucket" test "$(grep delete-objects "$CLOUD/calls" | grep -vc -- '--bucket test-state --expected-bucket-owner 000000')" = 0
fact "Terraform removed this bucket" in_calls 'state-bucket plan -destroy .*bucket_name=test-state$'
fact "Red Hat was asked before" test "$(grep -n 'search=product.id' "$CLOUD/calls" | cut -d: -f1)" -lt "$(grep -n -m1 delete-objects "$CLOUD/calls" | cut -d: -f1)"
fact "the guard stands again" guard_stands terraform/state-bucket
fresh roles-gone && RED_HAT="$(list demo)" refused "bucket: only Red Hat knows a cluster" "a cluster still stands" bucket
fact "the log names it" told '^Red Hat lists the cluster demo with the ID stubid. Its state is installing, and its creator is arn:'
fresh roles-gone && RED_HAT="$(list billing)" remove 0 "bucket: another setup's cluster, proven by its bucket" bucket billing@prod-state
fresh roles-gone && FOREIGN_PLAN="$(strange aws_s3_bucket '{"bucket":"prod-state"}')" refused "bucket: the plan holds another bucket" "not of this setup: aws_s3_bucket" bucket
fresh roles-gone && FOREIGN_PLAN="$(strange aws_kms_key '{"arn":"stub"}')" refused "bucket: the plan holds a key" "not of this setup: aws_kms_key" bucket
fresh roles-gone && FOREIGN_PLAN="$(strange aws_athena_database '{"name":"bills","bucket":"test-state"}')" refused "bucket: the plan holds a database that uses it" "not of this setup: aws_athena_database" bucket
fresh roles-gone && REFUSE=get-secret-value refused "bucket: the deploy account is deleted already" "bring it back first" bucket
folder test && fresh && refused "bucket: the roles stand" "these roles still use the bucket" bucket
fresh roles-gone && demo '{"resources":[{}]}' && refused "bucket: a state is not empty" "a cluster still stands" bucket
fresh roles-gone && role_state test >"$CLOUD/objects/admin/pipeline-trust/test.tfstate" && refused "bucket: the roles' state is not empty" "test.tfstate still holds" bucket
fresh roles-gone && demo 'not a state' && refused "bucket: a state is not readable" "could not be read" bucket
fresh roles-gone && echo lock >"$CLOUD/objects/clusters/demo/terraform.tfstate.tflock" && refused "bucket: a state is locked" "somebody works on a state" bucket
fresh roles-gone && ALL_GONE=true refused "bucket: the plan names nothing, and the bucket stands" "does not name the bucket test-state" bucket
fresh roles-gone && PLAN_EDIT='.resource_changes |= map(select(.type != "aws_s3_bucket"))' refused "bucket: the plan names only its settings" "Nothing was removed" bucket
fresh roles-gone && PLAN_EDIT='.resource_changes |= {one: .[0]}' refused "bucket: the plan holds no list of changes" "could not plan" bucket
fresh roles-gone && ANSWER=yes refused "bucket: the person does not agree" "you did not type test-state" bucket
fresh roles-gone && KEEPS_A_VERSION=true remove 1 "bucket: AWS keeps a version" bucket
fact "the bucket was not touched" test "$(grep -c ' apply ' "$CLOUD/calls")" = 0
every_refusal bucket roles-gone <<'CALLS'
list-roles |
list-objects-v2 | could not be read
list-objects-v2 --bucket test-state --expected-bucket-owner 000000 --query | what the bucket holds
s3 cp | could not be read
s3 cp s3://test-state/admin | or cannot be read
list-object-versions | did not list the versions
sso.redhat.com | could not be read
clusters_mgmt | could not be read
 init  | init failed
 plan | could not plan
 show | could not plan
CALLS
fresh roles-gone && OBJECT_LIST_ANSWER='' refused "bucket: AWS returned no object list with status zero" "could not be read" bucket
fresh roles-gone && VERSION_LIST_ANSWER='{"Objects":null}' refused "bucket: AWS returned no version list with status zero" "did not say what is left" bucket
fresh roles-gone && REFUSE=delete-objects halfway "bucket: AWS refuses to delete" "did not delete them" bucket
fresh roles-gone && REFUSE=list-object-versions AFTER=delete-objects halfway "bucket: no list after the first round" "did not list what is left" bucket
fresh roles-gone && GARBLED=true halfway "bucket: no readable list after the first round" "did not say what is left" bucket
fresh roles-gone && REFUSE=" apply " halfway "bucket: Terraform does not remove it" "the bucket still stands" bucket
folder test
cp "$work/prod/terraform/state-bucket/terraform.tfstate" "$work/test/terraform/state-bucket/terraform.tfstate"
fresh roles-gone && refused "bucket: this folder made production's bucket" "made the bucket prod-state, not test-state" bucket
rm "$work/test/terraform/state-bucket/terraform.tfstate" && refused "bucket: this folder made none" "this folder did not make one" bucket
unset ANSWER

# ---- runners ----
folder test && fresh && remove 0 "runners: the three" runners
fact "the other one stays, and is named" told 'others added to the project: 4 somebody else$'
fact "exactly three" test "$(grep -c -- '--request DELETE' "$CLOUD/calls")" = 3
PAUSED=false && export PAUSED && fresh && refused "runners: they still take jobs" "is not paused" runners
unset PAUSED
every_refusal runners "" <<<"type=project_type | is not paused"
fresh && REFUSE="runners/2 --request DELETE" halfway "runners: GitLab refuses the second one" "the runner 2 still stands" runners
fresh && REFUSE=type=project_type AFTER="--request DELETE" halfway "runners: no list at the end" "did not say what is left" runners

exit "$failed"
