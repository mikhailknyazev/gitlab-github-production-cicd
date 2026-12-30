# From an empty GitLab project to the first plan

With these steps, you set up a GitLab project and a test AWS account, run the quality gate (the pipeline for checks), and get a first plan for the example cluster `demo`. No cluster is created yet: that happens only when you release the plan and start apply.

**What it costs:** about USD 1 a month for the secrets, the alarm and a few objects in S3, plus the machine for the runners. The cluster comes later, with the first apply.

Look at the result of each step before you go on. Three of them matter most: the `rosa` CLI must show the AWS account and the Red Hat organization that you want to use, both service accounts must be able to sign in to Red Hat, and the first plan must end with a checksum ([what to try](../design/demonstrated.md#try-these-first-in-your-own-environment)).

[`README-example.md`](../../README-example.md), "Before the first real run", has the rules behind these steps, and [`forge-settings.md`](forge-settings.md) the reason for each GitLab setting.

## What you need

Collect the access, tools and subnet IDs before you start. To try only the quality gate, you need no account at AWS or Red Hat, and [the front page](../../README.md#the-first-check-in-your-copy) says which steps to leave out:

- **GitLab 19.6 with its newest patch** (19.6.4 or later, because the earlier ones have a critical security hole) at its final address, with its container registry switched on. For the lifecycle jobs, AWS must be able to read its public OIDC addresses ([`running-gitlab-ce.md`](running-gitlab-ce.md)). You need to be Owner of the group that gets the project, because some of the settings below need that role.
- **An AWS account** with ROSA enabled and an administrator's sign-in. Link it to the Red Hat organization that holds your ROSA subscriptions and clusters.
- **Two Red Hat service accounts**, program logins in that organization: one for plan, which may only read, and one for apply and destroy. Step 2 of [the example's setup](../../README-example.md#before-the-first-real-run) names their roles and shows how you store their secrets in AWS. A Red Hat administrator gives the roles and checks that the account for plan cannot change anything.
- **A Linux machine** with Bash, Docker, Git, `curl` 7.76 or newer, `tar`, `unzip`, `make` and `jq` 1.7 or newer for these commands. RHEL 9, Debian 12 and Ubuntu 22.04 bring jq 1.6, so take a newer one from [jq's download page](https://jqlang.org/download/).
- **A Linux machine for the runners** with Docker and [GitLab Runner](https://docs.gitlab.com/runner/install/linux-repository/). For a first plan, it can be the same machine. Keep 10 GB of its disk free for the job `check`, which downloads tools and Terraform's providers.

**For the first plan**, ask the network team for the intended subnet IDs and their zones. A successful plan does not prove that those subnets, routes or runner access work. Before the first apply, check the subnets and their tags in the cluster's AWS account, the runner's way into the private network, and Argo CD's credential for a private repository.

**Which cluster to create first:** the steps below plan `demo`, which has a private API. For the first cluster you create, `clusters/demo-public/` avoids needing a runner inside the VPC ([before the first apply](#what-is-left-before-the-first-apply)). Prepare both now only if you will use both: include `demo-public` in the role set's `cluster_names`, fill in its files, and add it to the `cluster` input's options.

Run the commands in Bash, one block after the other, and read what each block prints. Some ask you for a value. On a Mac, type `bash` in each new terminal first, because its own shell, zsh, reads some of these commands differently. For the offline checks, [the front page](../../README.md#run-the-offline-checks) says how to install the tools there.

## 1. Set the names once

You type each name only here, and all later commands read it. Change the values on the right.

```bash
# Purpose: one file with the names, and a short command for GitLab's API. It holds no secret.
# Common failure: a new terminal without the names. Read the file again there: . ~/cluster-setup.env
cat > ~/cluster-setup.env <<'EOF'
export AWS_REGION=us-east-1
export STATE_BUCKET=example-rosa-state           # unique across all AWS accounts
export ACCOUNT_ROLE_PREFIX=ManagedOpenShift
export PLAN_SECRET=red-hat-plan                  # the names of two new secrets in AWS
export DEPLOY_SECRET=red-hat-deploy
export ROLE_SET=cluster-lifecycle                # the first part of the names of the pipeline's three AWS roles
export GITLAB_HOST=gitlab.example.com
export GITLAB_GROUP=platform                     # for a group in a group: outer/inner
export GITLAB_PROJECT=clusters
export REGISTRY=registry.example.com             # ask GitLab's administrator; a project shows it under Deploy > Container registry
# Nothing to change from here on.
export PATH="$HOME/cluster-tools:$HOME/cluster-scanners/bin:$PATH"
export AWS_PAGER=""
group="${GITLAB_GROUP//\//%2F}"
project="projects/$group%2F$GITLAB_PROJECT"
image="$REGISTRY/$GITLAB_GROUP/$GITLAB_PROJECT/job"
gitlab() {
  curl --fail-with-body --silent --show-error --header "@$HOME/.gitlab-header" --header "Content-Type: application/json" \
    "https://$GITLAB_HOST/api/v4/$1" "${@:2}"
}
EOF
. ~/cluster-setup.env
```

**For a second environment,** such as production after test, keep the names of each one in a file of its own: `~/cluster-setup-test.env`, and later `~/cluster-setup-production.env`. The commands on this page always work on the environment that `~/cluster-setup.env` names. So before you change or remove an environment, copy its file there and load it with `. ~/cluster-setup.env`. Work in the environment's own folder, because this folder holds the Terraform state of its bucket. In the next command, take another folder than `~/clusters` for the second one. The tools are there already, so skip their installation.

**If two environments share one AWS account, give each cluster a name that only one of them uses.** A cluster's roles and its administrator's password carry this name in AWS. With a second `demo`, the pipeline for test could change the roles of production's cluster, and `scripts/remove-setup.sh` could not remove test while production's cluster stands. So the second environment needs another name than `demo` in `cluster_names` (step 3), for its folder below `clusters/`, in the files of that folder, and in the options of the input `cluster` in `.gitlab-ci.yml` (step 6). The other names in the file above must differ too. Only the Region, GitLab's addresses and `ACCOUNT_ROLE_PREFIX` can be the same, and the two secrets if both environments use the same accounts at Red Hat.

Copy the example, which is this whole repository without its `.git` folder, into a new folder, and work from there:

```bash
# Purpose: a folder of your own with all files of the example. The hidden ones count too: .gitlab-ci.yml is the pipeline.
# Common failure: copying with "*", which leaves the hidden files out.
git clone "<address-of-this-repository>" ~/clusters && rm -rf ~/clusters/.git && cd ~/clusters
```

Then install the pinned tools:

```bash
# Purpose: Terraform and the AWS CLI in the versions that the example was tested with.
# Common failure: another Terraform earlier in the PATH. The first line that is printed must say v1.15.4.
scripts/install-tools.sh "$HOME/cluster-tools"
```

You also need Red Hat's program `rosa`, for the sign-in to Red Hat and for the work on a cluster later. The pipeline does not use it:

```bash
# Purpose: the newest rosa, compared with Red Hat's checksum. On an Arm machine, take rosa-linux-arm64.tar.gz.
# Common failure: a search engine leads you to the folder clients/rosa/latest. It can hold an old
# version, which lacks newer options.
(
  work="$(mktemp -d)" && cd "$work" && file=rosa-linux.tar.gz from=https://mirror.openshift.com/pub/cgw/rosa/latest &&
    curl -fsSL --remote-name-all "$from/$file" "$from/sha256sum.txt" &&
    grep " $file\$" sha256sum.txt | sha256sum --check &&
    tar -xzf "$file" -C "$HOME/cluster-tools" rosa
) && rosa version
```

## 2. Sign in

The later steps create something in these three accounts, so make sure now that they are the right ones:

- **AWS:** sign in the way your organization does it. `aws sts get-caller-identity` must show the right account.
- **Red Hat:** run `rosa login --use-auth-code`. `rosa whoami` must show the same AWS account and your organization.
- **GitLab:** create a personal access token with the scope `api` under *Edit profile > Access*, valid for a few days. Store it so that it never stands in a command:

```bash
# Purpose: GitLab's token in a file that only you can read. curl takes it from there.
# Common failure: the token typed into a command. It then stays in the shell's history.
(umask 077; read -rsp "GitLab token: " token; printf 'PRIVATE-TOKEN: %s\n' "$token" > ~/.gitlab-header)
gitlab user | jq -er '.username | strings | select(length > 0)'
```

## 3. Prepare the AWS account

After this step, the pipeline's jobs can sign in to AWS without a stored key, and a mail warns you when the bill gets too high, once you have confirmed AWS's first mail. The step has five parts: the account-wide roles, the state bucket, the two Red Hat accounts, the pipeline's roles and the billing alarm.

### The account-wide roles

Red Hat's installer, its support and the worker nodes of every ROSA cluster in the account use these three roles, so they may exist already:

```bash
# Purpose: show the three account-wide roles for hosted control planes.
# Common failure: another prefix. "aws iam list-roles" shows what the account has.
for role in Installer Support Worker; do
  aws iam get-role --role-name "$ACCOUNT_ROLE_PREFIX-HCP-ROSA-$role-Role" --query Role.Arn --output text
done
```

If they are missing, run `rosa create account-roles --hosted-cp --prefix "$ACCOUNT_ROLE_PREFIX" --mode auto`.

### The state bucket

```bash
# Purpose: create the bucket for the state and the saved plans. Read the plan before you type yes.
# Common failure: a name that somebody else has. Names are unique across all AWS accounts.
terraform -chdir=terraform/state-bucket init -lockfile=readonly &&
  terraform -chdir=terraform/state-bucket apply -var="region=$AWS_REGION" -var="bucket_name=$STATE_BUCKET"
```

Terraform keeps the state of this step in `terraform/state-bucket/terraform.tfstate`, on your machine only. Keep that file; you need it to change or remove the bucket.

If a second person must agree before you change anything in AWS, save the plan, let that person read it, and apply exactly this file, in place of the command above. It works in the same way for the alarm and the roles below:

```bash
# Purpose: save the bucket plan for another person's review.
# Common failure: an old plan file from an earlier try. Go on only when this command has succeeded.
terraform -chdir=terraform/state-bucket init -lockfile=readonly &&
  terraform -chdir=terraform/state-bucket plan -out="$HOME/bucket.tfplan" \
    -var="region=$AWS_REGION" -var="bucket_name=$STATE_BUCKET"
```

When the other person has read this plan and agrees, apply it:

```bash
# Purpose: apply only the plan that somebody else has read, then delete its file. Terraform asks no question here.
# Common failure: keeping the plan file. It can hold secrets.
terraform -chdir=terraform/state-bucket apply "$HOME/bucket.tfplan" && rm "$HOME/bucket.tfplan"
```

### The Red Hat accounts for plan and deploy

```bash
# Purpose: store both service accounts. The values go from the prompt to AWS, not into a file or a command.
# Common failure: plan and deploy exchanged. Every apply then fails, and every plan may write.
(
  set -eo pipefail
  for name in "$PLAN_SECRET" "$DEPLOY_SECRET"; do
    read -rp "Client ID for $name: " id
    read -rsp "Client secret for $name: " secret; echo
    printf '%s\n%s\n' "$id" "$secret" | jq -Rn '{client_id: input, client_secret: input}' |
      aws secretsmanager create-secret --name "$name" --tags "Key=state-bucket,Value=$STATE_BUCKET" \
        --secret-string file:///dev/stdin --query Name --output text
  done
)
```

If AWS answers `ResourceExistsException`, the account already has a secret of that name. Look at its tag with `aws secretsmanager describe-secret --secret-id "<name>" --query Tags`. If `state-bucket` names your state bucket, it belongs to this setup: go on if it holds the account that this step means. If the tag is missing or names another bucket, leave the secret alone: change the name in `~/cluster-setup.env`, read that file again and repeat the command. The removal at the end of this page deletes only secrets with this tag. If the quality gate later reports one of these names as a leaked secret, choose a name without digits.

**Sign in once with each account.** Red Hat's cluster service may not know a new service account until the account has read its own entry. Before that, it can refuse other requests with status 422 and "The specified username does not exist". This command makes that first read, and it shows whether you stored the right values:

```bash
# Purpose: the first sign-in of both accounts. Red Hat answers with the name and the organization of each.
# Common failure: status 401. The ID or the secret was pasted wrongly, so store it again with put-secret-value.
for name in "$PLAN_SECRET" "$DEPLOY_SECRET"; do
  aws secretsmanager get-secret-value --secret-id "$name" --query SecretString --output text |
    jq -r '"user = " + (.client_id + ":" + .client_secret | tojson)' |
    curl -q -sS --fail --config - -d grant_type=client_credentials -d scope=openid \
      https://sso.redhat.com/auth/realms/redhat-external/protocol/openid-connect/token |
    jq -r '"header = " + ("Authorization: Bearer " + .access_token | tojson)' |
    curl -q -sS --fail --config - https://api.openshift.com/api/accounts_mgmt/v1/current_account |
    jq -r --arg name "$name" '"\($name): \(.username), organization \(.organization.name)"'
done
```

### The pipeline's roles

The jobs sign in to AWS through three roles: plan, deploy and access. Together they are a *role set*. AWS accepts the jobs because your GitLab is registered in the account as an *identity provider*. An account can hold only one for each address, so first look whether it knows your GitLab already:

```bash
# Purpose: list the identity providers that are there. Look for the address of your GitLab.
# Common failure: skipping this. The apply below then stops with "EntityAlreadyExists".
aws iam list-open-id-connect-providers --query 'OpenIDConnectProviderList[].Arn' --output text
```

If your GitLab is not in the list, Terraform creates the provider; skip the next command. If it is there, add the audiences of this pipeline to it. An audience is the word in a token that says whom it is meant for. The provider's other audiences stay as they are:

```bash
# Purpose: only for a provider that exists already. Let it accept the three audiences of this pipeline.
# Common failure: running this without a provider for your GitLab. AWS then answers "NoSuchEntity".
(
  set -eo pipefail
  provider="$(aws iam list-open-id-connect-providers --query "OpenIDConnectProviderList[?ends_with(Arn, '/$GITLAB_HOST')].Arn" --output text)"
  audiences="$(aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$provider" --query ClientIDList --output text)"
  audiences="${audiences//$'\t'/ }"
  for role in plan deploy access; do
    wanted="urn:$ROLE_SET:$role"
    case " $audiences " in
      *" $wanted "*) ;;
      *) aws iam add-client-id-to-open-id-connect-provider --open-id-connect-provider-arn "$provider" --client-id "$wanted" ;;
    esac
  done
)
```

If the command stops halfway, run the whole block again: it reads the provider's audiences first and adds only those that are missing. If it prints and adds nothing, all three were there already. If they belong to another setup, give your role set another name: change `ROLE_SET` in `~/cluster-setup.env`, read that file again and repeat the command. Step 6 names the places in the pipeline file that need the same name.

Then write down who may use the roles:

```bash
# Purpose: only this project's protected main branch may use the three roles. The file holds no secret.
# Common failure: a wrong group or project name. The apply passes, and AWS later refuses every job.
cat > terraform/pipeline-trust/trust.tfvars <<EOF
name                = "$ROLE_SET"
region              = "$AWS_REGION"
cluster_names       = ["demo"]
state_bucket        = "$STATE_BUCKET"
account_role_prefix = "$ACCOUNT_ROLE_PREFIX"

# Only if the account already has an identity provider for this GitLab:
# oidc_provider_arn = "<arn-of-the-identity-provider>"

red_hat_plan_secret_name   = "$PLAN_SECRET"
red_hat_deploy_secret_name = "$DEPLOY_SECRET"

gitlab = {
  host    = "$GITLAB_HOST"
  subject = "project_path:$GITLAB_GROUP/$GITLAB_PROJECT:ref_type:branch:ref:main:ref_protected:true"
}
EOF
```

If the provider was there already, take the `#` away from the line `oidc_provider_arn` and give it the ARN. If somebody keeps that provider with Terraform, ask them to add the audiences in their code too. Otherwise their next apply takes yours out again. The same happens if another set of roles of this example has created the provider, because its code names only its own audiences. Move the provider into a Terraform root of its own then ([how](several-accounts.md#if-several-sets-of-roles-share-the-provider)).

Then create the roles. The first time, the plan must only add. If it wants to change roles, another project uses this name already: answer no, and choose another `ROLE_SET`:

```bash
# Purpose: create the three roles. Their state goes into the state bucket, where no job can read it.
# Common failure: "The existing OIDC provider is missing these audiences". Run the command with "add-client-id" above.
terraform -chdir=terraform/pipeline-trust init -lockfile=readonly \
  -backend-config="bucket=$STATE_BUCKET" -backend-config="region=$AWS_REGION" \
  -backend-config="key=admin/pipeline-trust/$ROLE_SET.tfstate" -backend-config="use_lockfile=true" &&
  terraform -chdir=terraform/pipeline-trust apply -var-file=trust.tfvars
```

Terraform prints the ARNs of the roles. You need `deploy_role_arn` in step 6. If somebody else creates the roles for you, do steps 4 to 6 in the meantime, and leave only `creator_arn` open in step 6. Wait with steps 7 and 8 until you have this ARN. Step 7 is the only push to `main`, and it should find no runner yet. Commit `trust.tfvars` with the other files in step 7, so that every change to it is reviewed.

### The billing alarm

The alarm sends a mail when the AWS bill of the month passes a limit, for example because a forgotten cluster still runs. The alarm and its topic, which holds the mail addresses, are called `aws-bill-above-limit`. First look whether the account has them already:

```bash
# Purpose: count the alarms and topics with this name. Go on only if both numbers are 0.
# Common failure: going on with 1. AWS then overwrites the alarm without a word, and the removal deletes it.
aws cloudwatch describe-alarms --region us-east-1 --alarm-names aws-bill-above-limit --query 'length(MetricAlarms)'
aws sns list-topics --region us-east-1 --query "length(Topics[?ends_with(TopicArn, ':aws-bill-above-limit')])"
```

If one of them exists, keep it and skip the next command. At the removal, leave the alarm to whoever made it. Otherwise, switch on *Receive CloudWatch billing alerts* in the billing preferences of the account that pays, because the alarm has no data without it. Then:

```bash
# Purpose: an alarm for the AWS bill of the month, here at USD 50. It informs people and stops nothing.
# Common failure: an unconfirmed subscription. AWS sends a mail with a link first; until then nobody hears the alarm.
(
  set -eo pipefail
  terraform -chdir=terraform/cost-guard init -lockfile=readonly
  terraform -chdir=terraform/cost-guard apply -var="monthly_limit_usd=50"
  read -rp "Mail address for the alarm: " mail
  topic="$(terraform -chdir=terraform/cost-guard output -raw topic_arn)"
  aws sns subscribe --region us-east-1 --protocol email --notification-endpoint "$mail" \
    --topic-arn "$topic"
)
```

Look at the alarm some hours later. Until AWS has written the first number, it shows `INSUFFICIENT_DATA`. `OK` means that AWS knows the bill and that it is below the limit. `ALARM` with a reason that speaks of missing data means that the billing alerts are still off. `ALARM` with a number means that the month is above the limit already, so choose a higher one:

```bash
# Purpose: the alarm's state and the reason for it.
# Common failure: looking in the cluster's region. AWS keeps billing data in us-east-1 only.
aws cloudwatch describe-alarms --region us-east-1 --alarm-names aws-bill-above-limit \
  --query 'MetricAlarms[].[StateValue,StateReason]' --output text
```

As with the bucket, Terraform keeps this step's state only on your machine, in `terraform/cost-guard/terraform.tfstate`. Keep that file too.

Before you go on, remove the working folder of the roles. While it is there, `make check` asks for an AWS sign-in: `rm -r terraform/pipeline-trust/.terraform`.

## 4. Create the GitLab project

These commands create a private, empty project and put all its protective settings in place at once, so that you overlook none of them in GitLab's web pages. CI/CD stays switched off for now, so that no pipeline starts before the settings, the branch and the runners are ready.

```bash
# Purpose: create a private, empty project with CI/CD off, then set its protections.
# Common failure: 403. You are Maintainer of the group and not its Owner.
(
  set -eo pipefail
  cat > ~/project-settings.json <<'EOF'
{
  "ci_id_token_sub_claim_components": ["project_path", "ref_type", "ref", "ref_protected", "deployment_tier"],
  "ci_pipeline_variables_minimum_override_role": "no_one_allowed",
  "protect_merge_request_pipelines": false,
  "forking_access_level": "disabled",
  "ci_allow_fork_pipelines_to_run_in_parent_project": false,
  "shared_runners_enabled": false,
  "group_runners_enabled": false,
  "only_allow_merge_if_pipeline_succeeds": true,
  "allow_merge_on_skipped_pipeline": false,
  "visibility": "private",
  "ci_config_path": "",
  "builds_access_level": "disabled"
}
EOF
  namespace="$(gitlab "groups/$group" | jq -er '.id | numbers')"
  payload="$(jq -n --arg path "$GITLAB_PROJECT" --argjson group "$namespace" \
    '{path: $path, name: $path, namespace_id: $group, visibility: "private", builds_access_level: "disabled"}')"
  if created="$(gitlab projects --data "$payload")"; then
    jq -r .web_url <<<"$created"
    gitlab "$project" --request PUT --data @"$HOME/project-settings.json" >/dev/null
  else
    echo "Create did not confirm success. Ask GitLab for the project's exact path before a second create." >&2
    exit 1
  fi
)
```

If the answer is `has already been taken`, the group has a project of this name. Choose another `GITLAB_PROJECT` in step 1, write the new path into `terraform/pipeline-trust/trust.tfvars` too, and apply that folder again. Otherwise AWS refuses the pipeline's sign-in.

Compare the settings that GitLab has saved with the ones that you sent. GitLab ignores a field that it does not know, without an error. The answer must be `[]`; if it lists a field, correct this setting before you switch CI/CD on:

```bash
# Purpose: name every setting that differs from the file. An empty list [] is the good answer.
# Common failure: a GitLab that does not know every field. Leave CI/CD off until you know what this setting is called in your version.
(
  set -euo pipefail
  gitlab "$project" | jq -ec --slurpfile want ~/project-settings.json '
    if type != "object" then error("expected a project object") else
      . as $is | [$want[0] | to_entries[] | .key as $key |
        select(($is | has($key) | not) or ($is[$key] != .value)) |
        {key: $key, actual: $is[$key]}] | if length == 0 then . else error(tostring) end
    end'
)
```

## 5. Build the job image

With an image of your own, named by its digest, every job finds the same programs until a merge request changes that digest. The image holds what the scripts expect from the machine; the jobs install the pinned tools themselves.

```bash
# Purpose: build the image, push it to the project's registry, and show the address with its digest.
# Common failure: a build on another type of processor than the runners have. Add --platform linux/amd64 then.
mkdir -p ~/job-image && cat > ~/job-image/Dockerfile <<'EOF' &&
FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends bash ca-certificates curl tar unzip git jq make \
    diffutils findutils shellcheck python3 python3-venv && rm -rf /var/lib/apt/lists/*
EOF
docker build --tag "$image:1" ~/job-image &&
  username="$(set -o pipefail; gitlab user | jq -er '.username | select(length > 0)')" &&
  (set -o pipefail; sed 's/^PRIVATE-TOKEN: //' ~/.gitlab-header | docker login "$REGISTRY" --username "$username" --password-stdin) &&
  docker push "$image:1" &&
  image_digest="$(docker image inspect --format '{{index .RepoDigests 0}}' "$image:1")" && echo "$image_digest"
```

The last line is the image's address with its digest. You write it into the pipeline file in step 6, and step 8 gives it to the runners. Keep this image as long as a pipeline file names it, and let no cleanup rule of the registry delete it. Without it, no lifecycle job starts, not even destroy, and the job says `pull access denied` as if a right were missing. Docker keeps this sign-in on your machine. After the push, run `docker logout "$REGISTRY"`.

## 6. Fill in your values

A value that you forget here shows only in the pipeline, or even after the apply, so go through the table line by line:

| File | Line | Your value |
|---|---|---|
| `.gitlab-ci.yml` | `project_url:` | The project's web address |
| | `image:` | The address with the digest from step 5 |
| `ci/lifecycle.gitlab-ci.yml` | `name:` below `image:` | The same address |
| | `AWS_REGION=` and `STATE_REGION=` | Your region, twice in one line |
| | `STATE_BUCKET=` | The state bucket |
| | `role_prefix=` | Your AWS account number in place of `123456789012`: the `Account` from `aws sts get-caller-identity` |
| | `RED_HAT_PLAN_SECRET_ID=` and `RED_HAT_DEPLOY_SECRET_ID=` | Only if `PLAN_SECRET` and `DEPLOY_SECRET` have other values than in step 1 |
| `clusters/demo/cluster.tfvars` | `creator_arn` | `deploy_role_arn` from step 3 |
| | `openshift_version`, `channel` | A version from `rosa list versions --hosted-cp`, and its channel, such as `stable-4.22` |
| | `account_role_prefix`, `region` | As in step 1 |
| | `availability_zones` | The zones of your private subnets, in the same order as the subnets below |
| | `private_subnet_ids` | The IDs of your private subnets, one for each zone. A plan does not check whether they work |
| | `tags` | What your organization asks for |
| `clusters/demo/root-application.yaml` | `repoURL:` | The project's web address with `.git` at the end |

If you changed `ROLE_SET` in step 1, change these places in `ci/lifecycle.gitlab-ci.yml` too: `ROLE_SET_NAME`, and the five `aud:` lines that begin with `urn:cluster-lifecycle:`.

Then look for examples that are still there, because `make check` passes with them:

```bash
# Purpose: find examples that are still there. Comments and two lines with "destroy <cluster-name>" stay.
# Common failure: a value that has the right form and is wrong. Only the plan finds that.
grep -nE '<[a-z-]+>|123456789012|gitlab\.example\.com|example-rosa-state' \
  .gitlab-ci.yml ci/lifecycle.gitlab-ci.yml clusters/demo/*.tfvars clusters/demo/*.yaml terraform/pipeline-trust/trust.tfvars
```

## 7. Push once, then close main

After this step, nobody can change `main` without a merge request, so your team can read every change before it reaches a cluster. The push below is the only one to `main`. If Git asks for your user name and a password, give the token from step 2 as the password.

```bash
# Purpose: the first commit and its push. Git takes your name and address from GitLab if this machine has none.
# Common failure: no wait after the push. GitLab may still start a pipeline for it, or protect main itself. So the last
# command waits a minute.
(
  set -eo pipefail
  git init --initial-branch=main
  git config user.name >/dev/null || { name="$(gitlab user | jq -er '.name | select(length > 0)')"; git config user.name "$name"; }
  git config user.email >/dev/null || { email="$(gitlab user | jq -er '.commit_email | select(length > 0)')"; git config user.email "$email"; }
  origin="https://$GITLAB_HOST/$GITLAB_GROUP/$GITLAB_PROJECT.git"
  git remote get-url origin >/dev/null 2>&1 || git remote add origin "$origin"
  push_url="$(git remote get-url --push --all origin)"
  if [ "$push_url" = "$origin" ]; then
    git add . && git commit --message "The example with our values" && git push --set-upstream origin main && sleep 60
  else
    echo "This folder belongs to another repository. Nothing was pushed." >&2
    exit 1
  fi
)
```

When this block has ended, protect `main` and switch on CI/CD:

```bash
# Purpose: nobody can push to main any more, and CI/CD is on.
# Common failure: running this without a branch main in the project. GitLab then protects a branch that does not exist yet.
(
  set -euo pipefail
  current="$(gitlab "$project/protected_branches" | jq -er 'if type == "array" then map(select(.name == "main")) else error("invalid branch rules") end')"
  exact='.name == "main" and .allow_force_push == false and [.push_access_levels[].access_level] == [0] and [.merge_access_levels[].access_level] == [40]'
  if ! jq -e 'length == 1 and (.[0] | '"$exact"')' <<<"$current" >/dev/null; then
    case "$(jq length <<<"$current")" in 0) ;; 1) gitlab "$project/protected_branches/main" --request DELETE ;; *) exit 1 ;; esac
    gitlab "$project/protected_branches" --data '{"name": "main", "push_access_level": 0, "merge_access_level": 40, "allow_force_push": false}' |
      jq -ec 'select('"$exact"') |
        {name, push: [.push_access_levels[].access_level], merge: [.merge_access_levels[].access_level]}'
  fi
  gitlab "$project" --request PUT --data '{"builds_access_level": "enabled"}' |
    jq -er '.builds_access_level | select(. == "enabled")'
  gitlab "$project/pipelines?per_page=1" |
    jq -e 'if type == "array" and length == 0 then . else error("expected zero pipelines") end'
)
```

The block replaces GitLab's own protection of `main` and prints `{"name":"main","push":[0],"merge":[40]}`. If this rule is there already, it keeps the rule and prints no such line. The last two lines must be `enabled` and `[]`. If the block stops before them, run it again before you go on, because `main` may have no protection until then. Only with the message `expected zero pipelines` is `main` protected already: GitLab has started a pipeline for the push after all. Cancel it under **Build > Pipelines** and go on. It has done nothing yet, because you register the first runner in step 8. Level 0 is *No one* and level 40 is *Maintainers*, your deployers. Look for other rules that also match `main`, for example one of the group or one with a wildcard, because GitLab then takes [the most permissive rule](https://docs.gitlab.com/user/project/repository/branches/protected/#use-wildcard-rules).

`git status --ignored` shows what stays out: the state files and Terraform's working folders.

## 8. Register the runners

Register a runner for each kind of job. Then only the runner `check` takes code that has not been merged yet:

| Runner | Takes | Branches |
|---|---|---|
| `check` | Jobs without a tag: the quality gate | All |
| `lifecycle` | Jobs with the tag `lifecycle`: plan, apply, destroy | Protected ones only |
| `cluster-access` | Jobs with the tag `cluster-access`: bootstrap, verify | Protected ones only |

```bash
# Purpose: create the three runners in GitLab and write the configuration for their machine.
# Common failure: a runner without "locked" and "ref_protected". Another project or branch could then use it.
(
  set -euo pipefail
  umask 077
  : "${image_digest:?Set it to the address from step 5}"
  id="$(gitlab "$project" | jq -er '.id | numbers')"
  roster="$(gitlab "$project/runners" | jq -ec 'select(type == "array")')"
  [ "$roster" = '[]' ] || { echo "Project runners already exist. Check their registrations before continuing." >&2; exit 1; }
  printf 'concurrent = 2\ncheck_interval = 5\n' > ~/runner-config.toml
  while read -r name untagged branches seconds; do
    payload="$(jq -n --argjson id "$id" --arg name "$name" --argjson untagged "$untagged" \
      --arg branches "$branches" --argjson seconds "$seconds" '{runner_type: "project_type", project_id: $id, description: $name,
        tag_list: (if $untagged then [] else [$name] end), run_untagged: $untagged, locked: true, access_level: $branches,
        maximum_timeout: $seconds}')"
    runner="$(gitlab user/runners --data "$payload")"
    jq -r --arg name "$name" --arg host "$GITLAB_HOST" --arg image "${image_digest:?Set it to the address from step 5}" '"
[[runners]]
  name = \"\($name)\"
  url = \"https://\($host)\"
  id = \(.id)
  token = \"\(.token)\"
  executor = \"docker\"
  [runners.docker]
    image = \"\($image)\"
    privileged = false
    cap_drop = [\"ALL\"]
    security_opt = [\"no-new-privileges\"]
    disable_cache = true
    volumes = []"' <<<"$runner" >> ~/runner-config.toml
  done <<'EOF'
check true not_protected 2400
lifecycle false ref_protected 10200
cluster-access false ref_protected 6000
EOF
)
```

### Set up the runners' machine

The file that you have just made holds the runners' tokens. If your GitLab's certificate comes from your own authority, add `tls-ca-file = "<path>"` to each runner ([what else must know it](running-gitlab-ce.md#if-the-certificate-comes-from-your-own-authority)). Then copy the file to the runners' machine and run this there:

```bash
# Purpose: the runners' configuration, readable only for root.
# Common failure: a machine that has runners already. The command then changes nothing.
(
  set -eo pipefail
  if sudo grep -q '\[\[runners\]\]' /etc/gitlab-runner/config.toml; then
    echo "This machine has runners. Add the three [[runners]] parts to its file by hand."
  else
    [ "$?" -eq 1 ] || exit 1
    sudo install -m 600 ~/runner-config.toml /etc/gitlab-runner/config.toml && sudo systemctl restart gitlab-runner
  fi
)
```

Check that they are all online:

```bash
# Purpose: the runners as GitLab sees them.
# Common failure: "never_contacted". The service still reads its old configuration.
gitlab "$project/runners?type=project_type" | jq -r '.[] | [.description, .status] | @tsv'
```

One machine for all runners is enough to try a plan with your own code. The quality gate runs code that nobody has reviewed yet, and a plan job reads a Red Hat secret and Terraform's state. So give `check` a machine of its own before anybody else can open a merge request. Before the first apply, give each `lifecycle` and `cluster-access` job a new virtual machine ([`forge-settings.md`](forge-settings.md)).

## 9. Make the first change

A harmless change shows that the way through a merge request works: the job `check` runs, and GitLab allows the merge only when it is green:

```bash
# Purpose: a small change through a merge request. The quality gate must run and pass.
# Common failure: the job "check" stays pending. No runner takes jobs without a tag.
(
  set -eo pipefail
  git switch --create first-change
  printf '\nThis project runs the clusters of the platform team.\n' >> README.md
  git commit --all --message "Say whose clusters these are"
  git push --set-upstream origin first-change \
    -o merge_request.create -o merge_request.target=main -o merge_request.remove_source_branch
)
```

Git prints the address of the merge request. The `check` job takes several minutes. When it is green, merge.

## 10. Make the first plan

The first plan tests the sign-in, the lifecycle runner, the state bucket and the Red Hat account for plan in one go, and it creates no cluster.

1. Open *Build > Pipelines > New pipeline*. Keep the branch `main`, choose `demo` in the field `cluster`, and start it. From a terminal, this does the same: `gitlab "$project/pipeline" --data '{"ref": "main", "inputs": {"cluster": "demo"}}' | jq -r .web_url`
2. Open the job `plan` when it is done. A good one ends with this line and the checksum of the saved plan:

   ```text
   Plan saved for demo in the state bucket. SHA-256: <checksum>
   ```

   Without this line, the plan is not good, even if the log shows a count such as `Plan: 3 to add`. Terraform can print that count and still fail after it.

3. Read the plan above that line ([what to look for](../operations/plan-and-apply.md#read-the-plan)). For a new cluster, it creates resources and changes or deletes none.
4. If a line after it begins with *Before you release the apply*, correct what it names.

Now cancel the pipeline while `apply` waits for its release, because apply would create a cluster that costs money. Make a new plan on the day when you want the cluster, because by default, apply refuses one that is older than eight hours.

If the plan stops, its message usually names the cause:

| The job says | Look at |
|---|---|
| `Stopped: AWS refused the sign-in` | The subject in `trust.tfvars` against the project's path, and the first field of the settings in step 4 |
| `Stopped: <name> must come from the reviewed pipeline, not the job environment` | A variable that your GitLab, runner or image adds (`README-example.md`, step 5) |
| `Invalid value for variable` | `clusters/demo/cluster.tfvars` |
| Red Hat refuses the sign-in, for example `invalid_client` | The secret that `PLAN_SECRET` names: both values, and the account's role |

## What is left before the first apply

If one of these points is missing, you often notice it only after apply has created a cluster that costs money. So settle them first:

1. **The quota:** `rosa verify quota` must pass in the cluster's Region. If it does not, ask AWS for more. That can take days, so do it early.
2. **The network:** the VPC, its subnets with their tags, and for a private cluster the runner `cluster-access` inside it ([`network-prerequisites.md`](network-prerequisites.md)).
3. **The runners:** machines of their own for `lifecycle` and `cluster-access`, new for each job.
4. **The subject of the deploy job:** the line in the job's token that tells AWS where the job comes from. AWS accepts only the exact text, so compare it once with the test jobs in [`forge-settings.md`](forge-settings.md).
5. **Argo CD's credential,** because this project is private. `README-example.md`, step 2, has the commands. Make a deploy token with only `read_repository` and store it as the third secret. Then write `gitops_repo_secret_name = "<secret-name>"` into `trust.tfvars`, and plan and apply the roles again as in step 3. In `ci/lifecycle.gitlab-ci.yml`, take the "# " away from the line with `GITOPS_REPO_SECRET_ID` in the job `bootstrap`, and put the same name there. If one of the two is missing, bootstrap fails when the cluster costs money already.
6. **The alarm:** its state is `OK`, and its mail address is confirmed.
7. **A test cluster:** `clusters/demo-public/` has a public API and delete protection off. If you want to begin with it and have not prepared it yet, fill in its files, add its name to the input `cluster` in `.gitlab-ci.yml` and to `cluster_names` in `trust.tfvars`, and apply the roles again, after you have read their plan. Then make the cluster's first plan. The runner `cluster-access` must reach the cluster's public API.

When these changes are merged, start a pipeline for the test cluster you chose, and [read its plan and release it](../operations/plan-and-apply.md#release-it). From then on, the cluster costs money. Bootstrap and verify follow by themselves, and when verify is green, the cluster is ready. [`day2-and-production.md`](../operations/day2-and-production.md) shows how to work with it. Practice [its removal](../operations/removing-a-cluster.md), too.

## Remove the setup again

After this, the setup costs nothing more, and no job can sign in to your AWS account through it. A script removes one part per call. Before it removes anything, it makes sure that `~/cluster-setup.env`, this folder and the AWS account in which you are signed in belong to the same setup, and that nobody else needs the part. So with production's names in the folder of test, it stops and changes nothing.

### If another environment stays

Test and production can share an AWS account and some of its parts. If one of the two goes, these steps keep the other one's way into AWS open. Take them first:

- **The identity provider:** an AWS account has only one for each GitLab. If the roles that go have created it, move it first ([how](several-accounts.md#if-several-sets-of-roles-share-the-provider)).
- **The billing alarm:** it watches the bill of the whole account. If a cluster remains there, keep it: copy `terraform/cost-guard/terraform.tfstate` into the folder of the environment that stays, and leave out the part `alarm`.
- **The secrets:** if both environments read the same ones, leave out the part `secrets`. If the other one has copies of them in a second Region, make these copies independent first ([how](several-accounts.md#3-prepare-the-account)).
- **The state bucket:** if it holds the state of the identity provider, move that state to the other bucket first. In the provider's folder, run the `terraform init` from the day when you made it, with `-migrate-state` and the other bucket's name and Region. `terraform plan` must then show no changes. Terraform leaves the old copy behind, and the script does not empty a bucket with a state that still holds something. So delete the copy: `aws s3 rm "s3://<old-bucket>/admin/forge-provider.tfstate"`. If the folder lies in the environment that goes, move it too.
- **What stays in any case:** the three account roles (`<prefix>-HCP-ROSA-...`), a VPC and Red Hat accounts that both use.
- **At the end,** run `terraform plan` in `terraform/pipeline-trust/` of the environment that stays. It must show no changes.

### Remove it, step by step

First destroy every cluster [through its pipeline](../operations/removing-a-cluster.md). Without the roles and the state, the pipeline can no longer do that. Then copy the names of the environment that goes to `~/cluster-setup.env`, change to its folder, and sign in to its AWS account as in step 2.

Run the commands of this table from top to bottom, because each part needs what a later one removes. Read what a command prints before you start the next one. `Stopped: ...` names what is in the way. Repair that, and repeat the same command:

| Command | What it removes |
|---|---|
| `scripts/remove-setup.sh pause` | Nothing yet. If no cluster stands, it pauses the three runners and waits until no job can create one |
| `scripts/remove-setup.sh roles` | The three roles in AWS, and the identity provider if they own it |
| `scripts/remove-setup.sh alarm` | The billing alarm and its mail list, if this setup made them |
| `scripts/remove-setup.sh audiences` | Only if you ran the command with `add-client-id` in step 3: the three audiences of this setup |
| `scripts/remove-setup.sh provider` | Only if the identity provider has a Terraform root of its own in `admin/forge-provider`, and this is the last set of roles |
| `scripts/remove-setup.sh bucket` | The state bucket with the history of every state, for good. Copy first what your organization must keep |
| `scripts/remove-setup.sh secrets` | The two Red Hat accounts in AWS Secrets Manager, and Argo CD's credential if `trust.tfvars` names it |
| `scripts/remove-setup.sh runners` | The three runners in GitLab |

**Before Terraform removes something, you see its plan.** The script makes sure that the plan holds only this part, and asks you to type a word. Then it carries out exactly this plan. If somebody has changed the state in the meantime, Terraform refuses the plan, and you repeat the command.

**`pause` takes a little more than ten minutes.** It looks for clusters in the states and in Red Hat's list for your AWS account, because a create that was cut off can leave a cluster that only Red Hat knows ([what to do then](../operations/removing-a-cluster.md#a-create-that-was-cut-off)). A job that already runs goes on, and the command stops for it. Afterwards it asks again for ten minutes, because the last job may have created something. If it finds a cluster, resume the runners in the project under *Settings > CI/CD > Runners*, and destroy the cluster through the pipeline. If another setup in the same AWS account still has a cluster, give it to `pause`, `roles`, `bucket` and `secrets` together with that setup's state bucket, for example `scripts/remove-setup.sh pause billing@prod-state`. The script goes on only if this bucket proves that the other setup can still remove the cluster: it must hold the state of the roles that created the cluster, by Red Hat's record, and the state of exactly this cluster. It also stops if somebody made the cluster in another way. Then ask the people who run it, and do the rest [by hand](../../README-example.md#remove-everything-again).

**`roles` is for the person who created the roles.** If a colleague did that in step 3, leave this command to them. If it stops because others sign in through the identity provider, none of their jobs could reach AWS after this removal. Give the provider a Terraform root of its own first, repeat the command, and then take this setup's three audiences out of the new root.

**`alarm` names the people who get its mail.** Ask them before you type the word, because other work in the account may rely on this alarm. If you took the alarm over from an environment that is gone, its state file is in this folder, so the command works for you too.

**`bucket` works only in the folder that created the bucket,** because `terraform/state-bucket/terraform.tfstate` proves that it did. If that file is gone, let somebody who knows your account look at the bucket. The command stops if a state in the bucket still holds something, or if somebody works on one. With the states goes the last trace of a cluster in AWS, so it asks Red Hat once more whether one stands. This question needs the deploy account, and that is why the secrets go after the bucket.

**`secrets` deletes only what this setup has stored.** It looks at the tag `state-bucket` from step 3, and it asks AWS for every role that a job can take whether this role may read the secret. AWS cannot say which people or programs use a secret besides. That is why it keeps a deleted secret for 30 days: `aws secretsmanager restore-secret --secret-id "<name>"` brings it back. Until then, AWS refuses a new secret of the same name. Before the deploy account goes, the command asks Red Hat once more whether a cluster stands.

**The three account-wide roles stay in AWS,** because every ROSA cluster with hosted control planes in the account may use them, also one of another team. They cost nothing, so leave them if you cannot ask everybody who may create or run a cluster in this account. If nobody needs them any more, this command deletes them:

```bash
# Purpose: delete the three account-wide roles for hosted control planes.
# Common failure: a cluster still uses them. rosa stops only for a cluster that your Red Hat account can see.
rosa delete account-roles --hosted-cp --prefix "$ACCOUNT_ROLE_PREFIX" --mode auto
```

If `rosa` finds no such roles, check that you are in the right AWS account and that the prefix is right. If both are, the roles are gone already. With any other message, they are still there.

**What is left outside AWS,** in this order, because the later items still help with the earlier ones. If another environment stays, leave out what it uses too, such as the service accounts, your token and the tools:

1. **The runners' machine.** It still has the file `/etc/gitlab-runner/config.toml` with the tokens, and the service goes on asking GitLab for jobs. If the machine was only for this pipeline, delete it. If it has other runners too, take the three `[[runners]]` parts out of the file and restart the service. The runners of another environment have the same three names, so compare the `id` first. If GitLab still lists a runner in the project, somebody else added it. Ask them before you delete the project.
2. **Argo CD's deploy token,** if you made one. It can read the repository even after you delete the project, until GitLab removes the project for good. `gitlab "$project/deploy_tokens"` shows its number beside the name that you gave it, and `gitlab "$project/deploy_tokens/<number>" --request DELETE` ends it.
3. **The GitLab project.** Your GitLab may keep a deleted project for some days, often 30, before it is really gone.
4. **The two Red Hat service accounts,** in Red Hat's console, if you made them only for this setup. If something else uses them too, keep them.
5. **Your GitLab token.** `gitlab personal_access_tokens/self --request DELETE` ends it.
6. **The files on your computer.** Delete `~/.gitlab-header` and `~/runner-config.toml`, because they hold tokens. `~/cluster-setup.env`, `~/project-settings.json`, and the folders `~/job-image`, `~/cluster-tools` and `~/cluster-scanners` hold none. Keep the working folder until the bucket and the alarm are gone, because it holds what Terraform knows about them.
