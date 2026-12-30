# Several accounts and more than four clusters, on GitLab

Use this layout when you add another AWS account, or when you have more clusters than one set of AWS roles can serve. Each account gets a GitLab project of its own. The Terraform code, the scripts and the pipeline stand once in a shared project, and each account's project names the exact commit of it that it uses. So you repair the code in one place, and the approvers of each account decide when their clusters get the new version.

Try the whole layout with a test cluster first, before other clusters depend on it.

Two terms first:

- **A set of roles** is the lifecycle pipeline's three AWS roles: plan, deploy and access. One set serves at most four clusters, fewer with long names, because IAM limits the size of a role's policies ([why](../reference/roles-in-detail.md#limits-to-plan-for)). More clusters need another set.
- **A GitLab project of its own** for an AWS account is a repository with its own pipeline, its own approvers and the files of that account's clusters. The roles in that account trust only this project.

**On GitHub,** the example's workflows read one set of role names from the repository's variables, so one repository serves up to four clusters. For more, there are two ways. If you expect many clusters, let the workflows choose the set by the cluster's name, as the pipeline file on GitLab does. One repository then serves them all, but the example does not contain this code, so try it on a test cluster first. The other way needs no new code: a further repository with the same content for the next four clusters. In return, you merge each update of the shared code into every repository. Give each one its own `name`, `repo_claim` and `repository` in `terraform/pipeline-trust`, and set its variable `ROLE_SET_NAME` to its `name`. If two copies use the same AWS account, take the identity provider out of both, as in section 3 with `url = "https://token.actions.githubusercontent.com"`. One shared repository, as on GitLab, would save these merges, but it needs reusable workflows and a trust of its own. That can pay with many copies.

## What you build

Each account has a GitLab project with approvers of its own, and the AWS roles in the account trust only this project. So a job of the test project cannot take production's roles. Red Hat has rights of its own, so [separate these too](../operations/test-to-production.md#red-hats-side-of-the-separation).

```mermaid
%%{init: {
  "theme": "base",
  "themeVariables": {
    "primaryColor": "#1e40af", "primaryTextColor": "#1e293b", "primaryBorderColor": "#1e3a8a",
    "secondaryColor": "#047857", "secondaryTextColor": "#1e293b", "tertiaryColor": "#7c3aed",
    "tertiaryTextColor": "#1e293b", "lineColor": "#475569", "textColor": "#1e293b",
    "mainBkg": "#f8fafc", "nodeBorder": "#64748b", "titleColor": "#1e293b",
    "clusterBkg": "#f1f5f9", "clusterBorder": "#94a3b8",
    "edgeLabelBackground": "#f1f5f9", "fontSize": "12.5px",
    "actorBkg": "#f1f5f9", "actorTextColor": "#1e293b", "actorBorder": "#64748b",
    "actorLineColor": "#94a3b8", "signalColor": "#475569", "signalTextColor": "#1e293b",
    "labelBoxBkgColor": "#f1f5f9", "labelBoxBorderColor": "#94a3b8", "labelTextColor": "#1e293b",
    "loopTextColor": "#1e293b", "noteBkgColor": "#f1f5f9", "noteTextColor": "#1e293b",
    "noteBorderColor": "#94a3b8", "sequenceNumberColor": "#ffffff"
  },
  "flowchart": {"nodeSpacing": 22, "rankSpacing": 34, "wrappingWidth": 300}
}}%%
flowchart TB
    classDef forge fill:#475569,stroke:#334155,color:#fff,rx:8,ry:8
    classDef cloud fill:#047857,stroke:#065f46,color:#fff,rx:8,ry:8
    classDef inside fill:#7c3aed,stroke:#5b21b6,color:#fff,rx:8,ry:8
    subgraph GL ["GitLab"]
        direction TB
        S["platform/shared<br/>Terraform, scripts,<br/>pipeline file"]:::forge
        A["platform/account-a<br/>its clusters' files,<br/>its own approvers"]:::forge
        B["platform/account-b<br/>its clusters' files,<br/>its own approvers"]:::forge
        S -->|"fixed<br/>release"| A & B
    end
    subgraph AA ["AWS account A, for test"]
        RA["Set of roles 1<br/>trusts only account-a"]:::cloud
        BA["Its state bucket,<br/>its two Red Hat secrets"]:::cloud
        CA["Up to four clusters"]:::inside
        RA -->|"access"| BA
        RA -->|"manages"| CA
        BA ~~~ CA
    end
    subgraph AB ["AWS account B, for production"]
        RB["Sets of roles 1 and 2<br/>trust only account-b"]:::cloud
        BB["Its state bucket,<br/>its two Red Hat secrets"]:::cloud
        CB["Up to four clusters<br/>for each set"]:::inside
        RB -->|"access"| BB
        RB -->|"manages"| CB
        BB ~~~ CB
    end
    A --> RA
    B --> RB
```

*Each account's roles trust one project. New shared code reaches an account only when somebody changes the pinned commit in its project.*

| Project | What it holds | Who may change it |
|---|---|---|
| `platform/shared` | The full example: `terraform/`, `scripts/`, `bootstrap/` and `ci/lifecycle.gitlab-ci.yml` | The platform team |
| `platform/account-a`, one per AWS account | That account's cluster folders, the content that its clusters have in common (`common/`), a short pipeline file and the shared code as a Git submodule | People authorized to release changes in that account |

- **Terraform's state and the two Red Hat secrets** are in the AWS account that uses them. Each secret holds the sign-in of a Red Hat service account, a program login in your Red Hat organization.
- **For another AWS Region,** make another project with a state bucket and secrets in that Region, because a project's pipeline file names one Region. Its clusters and its set of roles need names that the first Region does not use, because IAM roles belong to the whole account.
- **A job signs in to AWS as the account's project,** also when its code comes from the shared project.

## 1. Prepare the shared project

After this step, one pipeline file serves the projects of all accounts, and you repair a mistake in it once. First create `platform/shared` with [`first-setup.md`](first-setup.md), steps 1, 2 and 4 to 9. In step 2, sign in only to GitLab. Step 3 falls away, because this project needs no AWS account. In step 6, fill in only the project's address and the job image, and in step 8, register only the runner `check`. Do not leave out step 7: whoever can push to this `main` writes the code that later runs with production's roles. Make the changes below through merge requests.

In `ci/lifecycle.gitlab-ci.yml` of the shared project, turn everything that differs between the accounts into inputs: the account, the Region, the bucket, the set of roles, and the secret with which Argo CD reads a private project.

1. Add these inputs beside `cluster`:

   ```yaml
       account_id:
         regex: ^[0-9]{12}$
       role_set:
         regex: ^[A-Za-z0-9][A-Za-z0-9_+=,.@-]{0,56}$
       state_bucket:
         regex: ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$
       # The Region of the clusters, the state bucket and the secrets.
       region:
         regex: ^[a-z]{2}(-[a-z]+)+-[0-9]+$
       # Empty: the project is public, and Argo CD needs no credential. If the project was private before, write
       # none instead: bootstrap then removes the old credential from the cluster.
       gitops_repo_secret:
         default: ""
         regex: ^[a-zA-Z0-9/_+=.@-]{0,512}$
   ```

2. Let the runner fetch the submodule, in `.lifecycle`:

   ```yaml
     variables:
       GIT_SUBMODULE_STRATEGY: normal
   ```

   `scripts/gitlab-guard.sh` refuses variables that it does not know. So remove this one in the first line of `before_script`; by then, the runner has used it:

   ```yaml
       - unset GIT_SUBMODULE_STRATEGY
   ```

3. Replace the fixed values further down in `before_script`:

   ```yaml
       - >-
         export AWS_REGION='$[[ inputs.region ]]' STATE_REGION='$[[ inputs.region ]]'
         STATE_BUCKET='$[[ inputs.state_bucket ]]' ROLE_SET_NAME='$[[ inputs.role_set ]]'
   ```

   ```yaml
       - role_prefix="arn:aws:iam::$[[ inputs.account_id ]]:role/$ROLE_SET_NAME"
   ```

   In the job `bootstrap`, put this line in place of the two comment lines about Argo CD's secret:

   ```yaml
       - export GITOPS_REPO_SECRET_ID='$[[ inputs.gitops_repo_secret ]]'
   ```

   The two Red Hat secrets have fixed names in this file, so give them the same names in every account and Region.

4. Change the five lines that begin with `aud: urn:cluster-lifecycle:`, so that each names the set of roles: `aud: urn:cluster-lifecycle:plan` becomes `aud: urn:$[[ inputs.role_set ]]:plan`, and the same for `deploy` and `access`. If you forget one, AWS refuses that job's sign-in. Leave the two lines with `urn:rosa-cluster:` as they are, because the cluster accepts exactly those.

5. Pass the new inputs in the shared project's own `.gitlab-ci.yml`, so that its quality gate still passes. Nobody starts a cluster from this project, so take the name `demo` out of its form as well:

   ```yaml
         options: [""]
   ```

   ```yaml
         # Made-up values. No role trusts this project, so no run from here could create a cluster.
         account_id: "000000000000"
         region: us-east-1
         role_set: none
         state_bucket: none-none
   ```

Give these rights in GitLab:

- Everybody who opens a merge request, starts a run, or releases apply or destroy, needs at least **Reporter** in the shared project. GitLab reads the included file and clones the submodule with that person's rights. Without the right, no pipeline starts, and GitLab's message names the shared project as not found or access denied.
- **A program that starts runs** needs the same right, and an access token of the account's project does not have it: the token's bot belongs to this one project, and GitLab does not let you add it to another. Give the program an account of its own that is a member of both projects. A token of the group that holds both also works, but it reaches every project in the group, so do not use one if production is in there too.
- Each account's project must be in the list **Job token permissions** in the shared project's settings, so that its jobs can clone the submodule. They need it, too, to pull a job image from the shared project's registry. If a project is missing there, the job stops when it fetches the code, before any script runs, and the message names the project.

## 2. Make a project for an account

The account's approvers get a small project in which every change concerns their own clusters. It uses the shared code through a submodule and links:

```bash
git init -b main account-a && cd account-a
git remote add origin https://gitlab.example.com/platform/account-a.git # Git reads "../shared.git" from here
git submodule add ../shared.git shared
ln -s shared/scripts scripts
ln -s shared/terraform terraform
ln -s shared/bootstrap bootstrap
ln -s shared/Makefile Makefile
cp shared/.gitignore .gitignore # keeps .plans/ and Terraform's own files out of Git
mkdir clusters admin
cp -R shared/clusters/demo clusters/a01 # once for each cluster
```

In the copy, change `cluster_name` and the other values in `cluster.tfvars`. In `root-application.yaml`, `path` becomes `clusters/a01/gitops`, and `repoURL` names this project, not the shared one.

Keep these links. The scripts look for `clusters/` beside the path from which they were called. Called as `shared/scripts/plan.sh`, they stop with "clusters/a01/cluster.tfvars does not exist". Called through the links, they work in the account's project, and they compare the commit with the newest one on the `main` of that project.

On your own machine, always clone with `git clone --recurse-submodules`. Otherwise the scripts are missing when you have to destroy a cluster from a terminal. After each `git pull`, run `git submodule update --init`. Before a plan or a destroy from a terminal, `git status` must show no change, also none in `shared`, because the scripts do not notice a changed `shared/`.

Create `.gitlab-ci.yml`. This one serves up to four clusters with one set of roles:

```yaml
spec:
  inputs:
    cluster:
      default: ""
      options: ["", a01, a02]
---
workflow:
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'

stages: [check, plan, apply, bootstrap, verify, destroy]

include:
  - project: platform/shared
    ref: <full commit of the shared project>
    file: ci/lifecycle.gitlab-ci.yml
    rules:
      - if: '"$[[ inputs.cluster ]]" =~ /^(a01|a02)$/'
    inputs: &account
      cluster: $[[ inputs.cluster ]]
      default_branch: main
      project_url: https://gitlab.example.com/platform/account-a
      account_id: "<account-id>"
      region: us-east-1
      state_bucket: example-state-a
      role_set: lifecycle-1
      gitops_repo_secret: argo-cd-read-access # only for a private project

check:
  stage: check
  image: "<registry>/<image>@sha256:<digest>"
  variables:
    GIT_SUBMODULE_STRATEGY: normal
  rules:
    - if: '"$[[ inputs.cluster ]]" == ""'
  script:
    # This job runs code that nobody has reviewed yet, so it must hold no credential (Part 3 of the article).
    - export PATH=/usr/local/bin:/usr/bin:/bin
    - unset BASH_ENV ENV
    - scripts/no-credentials.sh
    # The pipeline file and the scripts must come from the same commit: every "ref" here names the submodule's.
    - |
      commit="$(git ls-tree HEAD shared | awk '{print $3}')"
      test -n "$commit"
      test "$(awk '$1 == "ref:" {print $2}' .gitlab-ci.yml | tr -d "\"'" | sort -u)" = "$commit"
    # A cluster's file is often copied from another project. It must name this project's Region and deploy roles.
    - |
      for file in clusters/*/cluster.tfvars; do
        [ -e "$file" ] || continue # a project without a cluster
        grep -qE '^region += "us-east-1"' "$file" &&
          grep -qE '^creator_arn += "arn:aws:iam::<account-id>:role/lifecycle-[0-9]-deploy"' "$file" ||
          { echo "Stopped: $file names another Region or another deploy role"; exit 1; }
      done
```

- **Full commits in `ref`,** never a tag, because a tag can move. The job `check` compares `ref` with the submodule's commit, because GitLab does not.
- **Put every cluster of the form's list into the rule.** Otherwise GitLab gives an error about an empty pipeline, and nothing runs.
- **Give the runner of the job `check` no AWS role.** The job does not install the AWS CLI, so `no-credentials.sh` cannot ask here whether the machine has a role.
- Add checks for the clusters' files to the job `check`, such as `terraform fmt -check` and Gitleaks. The full quality gate stays in the shared project.

### Add a second set of roles for a fifth cluster

Before you add a cluster that no longer fits into the first set, create a second one ([the steps](#3-prepare-the-account)). In the pipeline file, include the shared file once more, with a rule that names only the clusters of the new set. The second entry takes the other settings from the first:

```yaml
  - project: platform/shared
    ref: <full commit of the shared project>
    file: ci/lifecycle.gitlab-ci.yml
    rules:
      - if: '"$[[ inputs.cluster ]]" =~ /^(a05|a06)$/'
    inputs:
      <<: *account
      role_set: lifecycle-2
```

Never leave the rules out. GitLab would take both entries without a word, the last one would win, and `a01` would run with the wrong roles. In the cluster files of the second set, `creator_arn` names the role `lifecycle-2-deploy`.

Protect the branch and set up the project and its own runners as in [`forge-settings.md`](forge-settings.md), for each account's project.

## 3. Prepare the account

You do most of this work once for each account, and all its later clusters use the result.

**Settle three points some weeks before the first create,** because other people decide on them:

- **The quota:** a new account starts with 5 vCPUs for ordinary EC2 instances, and ROSA [needs 32](https://github.com/openshift/openshift-docs/blob/main/modules/rosa-required-aws-service-quotas.adoc). An upgrade also needs one more worker in each pool. AWS reviews large requests, and that can take a while.
- **The organization's rules:** production accounts often have stricter service control policies than test accounts. They must [allow what ROSA needs](https://docs.aws.amazon.com/rosa/latest/userguide/set-up.html). So create a small cluster in the production account too, before the real one, and remove it again.
- **The support plan:** AWS supports ROSA only in accounts with a paid support plan for production. AWS [changes these plans](https://docs.aws.amazon.com/awssupport/latest/user/support-plans-eos.html) on January 1, 2027, so check which one your account has then. If your company has a contract for ROSA, also ask which account pays. In this example, each account pays for its own clusters (`aws_billing_account_id` in `terraform/cluster/cluster.tf`), and this is fixed when a cluster is created.

From a clone of the account's project, follow "Before the first real run" in [`README-example.md`](../../README-example.md). It describes one project that holds everything, so these points differ here:

| Step there | In an account's project |
|---|---|
| 1, the state bucket | Terraform keeps the state of this step in `shared/terraform/state-bucket/`, and a new clone does not have it. Copy the file to a safe place outside the clone, and do the same in step 4 with the state of `terraform/cost-guard/`. For a second Region, use a second clone. |
| 2, the secrets | Create the state bucket and the secrets once for each Region that the account uses, and the billing alarm once in the account that pays. |
| 3, the pipeline's roles | Add the line `name = "lifecycle-1"`, with the value of `role_set` in the pipeline file. Keep the values in the account's own project, as `admin/trust-<name>.tfvars`, because `terraform/` is a link into the shared code. The audiences are `urn:<role-set>:plan` and so on, not `urn:cluster-lifecycle:plan`. Set `gitops_repo_secret_name` to the name that you pass as `gitops_repo_secret`. |
| 6, the values | The Region, the bucket, the set of roles and the account number are inputs in this project's own `.gitlab-ci.yml`. Leave `ci/lifecycle.gitlab-ci.yml` as it is. |
| 6, the job image | If the image is in the shared project's registry, that project must allow this one to pull it (section 1). |

**If the account gets more than one set,** for example for two Regions, create the identity provider first, in a Terraform root of its own ([how](#if-several-sets-of-roles-share-the-provider)), and give its ARN to every set as `oidc_provider_arn`. If the first set creates it, you have to move it later, and a mistake there locks out every job.

```bash
# Purpose: create the roles of one set, with values that are committed in the account's own project.
# Common failure: a file inside terraform/. It belongs to the shared code, and this project cannot commit it.
terraform -chdir=terraform/pipeline-trust apply -var-file="$PWD/admin/trust-<name>.tfvars"
```

For a second Region of the same environment, AWS can copy a secret, so that nobody has to handle its value again. **Do not copy `red-hat-plan` and `red-hat-deploy` from test to production.** Test's pipeline would then hold the Red Hat account that can delete production's cluster. Store production's own pair in its Region; the names can be the same, because each Region has its own secrets. The copy has the same name:

```bash
aws secretsmanager replicate-secret-to-regions --region "<first-region>" --secret-id red-hat-plan \
  --add-replica-regions Region="<second-region>"
```

Before the first job in the second Region uses the copy, run `aws secretsmanager describe-secret` in the original Region. Under `ReplicationStatus`, the second Region must show `InSync`, also if AWS says that the copy exists already.

Do the same for `red-hat-deploy` and, for a private repository, for Argo CD's secret. AWS refuses to delete a secret that still has copies. To keep a copy when the first secret goes, make it independent in its own Region: `aws secretsmanager stop-replication-to-replica --region "<second-region>" --secret-id red-hat-plan`.

For each further set, repeat only step 3 of [`README-example.md`](../../README-example.md#before-the-first-real-run), which creates the pipeline's AWS roles. Give each set its own `name`, `cluster_names`, key for the state and `admin/trust-<name>.tfvars`. When you change from one set to another, use `terraform init` with `-reconfigure`, never with `-migrate-state`. That would copy the first set's state, and the next apply would change the first set's roles into the second's.

**Argo CD** clones submodules with the credential of the repository ([Argo CD: Git submodules](https://argo-cd.readthedocs.io/en/stable/user-guide/private-repositories/#git-submodules)). A deploy token of one project cannot read the shared one. So bootstrap switches submodules off in Argo CD, before the first sync, as soon as the project has a file `.gitmodules` (step 3 in `scripts/bootstrap.sh`). The deploy token of the account's project is then enough, and nobody has to do anything by hand. Keep everything that Argo CD needs in the account's project, not in `shared/`.

**Alternative:** a deploy token of the whole group with `read_repository`. Argo CD can then also use files from `shared/`. In return, the token reads every project of the group, so choose it only if Argo CD may read them all, and take the setting out of `scripts/bootstrap.sh`.

### If several sets of roles share the provider

The lifecycle jobs sign in to AWS through GitLab's identity provider. An AWS account has only one such provider for each GitLab address, so agree on who looks after it.

#### Other pipelines use the provider already

Do not import it into Terraform, because Terraform could then remove the audiences of the other pipelines. Add only your own audiences, one at a time. This command cannot remove what others need:

```bash
# Purpose: add one audience to a provider that others use too. Repeat it for plan, deploy and access of each set.
# Common failure: an import, or "update". Both replace the whole list, and other pipelines can no longer sign in.
aws iam get-open-id-connect-provider --open-id-connect-provider-arn "<provider-arn>" --query ClientIDList &&
aws iam add-client-id-to-open-id-connect-provider --open-id-connect-provider-arn "<provider-arn>" \
  --client-id "urn:<role-set>:plan"
```

Give the provider's ARN to every set as `oidc_provider_arn`. When you retire a set, delete its roles first. Then take out exactly its three audiences with `remove-client-id-from-open-id-connect-provider`, and compare the list with the one that you kept.

#### Only your own sets use the provider

With more than one set, the provider needs a Terraform root of its own. If the first set owns it, that set's next apply takes out the audiences that were added for the others. An administrator applies this once, as the file `main.tf` in a folder of its own such as `admin/forge-provider/`:

```hcl
terraform {
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  backend "s3" {} # bucket, region, key and use_lockfile come from "terraform init -backend-config=..."
}

provider "aws" {
  region = "us-east-1" # IAM has no Regions, but the provider asks for one
}

resource "aws_iam_openid_connect_provider" "gitlab" {
  url = "https://gitlab.example.com"
  client_id_list = [
    for pair in setproduct(["lifecycle-1", "lifecycle-2"], ["plan", "deploy", "access"]) :
    "urn:${pair[0]}:${pair[1]}"
  ]
  lifecycle {
    prevent_destroy = true # without the provider, no job of any set can sign in
  }
}

output "oidc_provider_arn" {
  value = aws_iam_openid_connect_provider.gitlab.arn
}
```

Keep its state in the bucket of the environment that stays longest, normally production's:

```bash
terraform -chdir=admin/forge-provider init \
  -backend-config="bucket=<state-bucket>" -backend-config="region=<state-region>" \
  -backend-config="key=admin/forge-provider.tfstate" -backend-config="use_lockfile=true"
```

Give the ARN from the output to every set as `oidc_provider_arn`.

#### A set of roles owns the provider already

Move the provider before you set `oidc_provider_arn`. Otherwise Terraform deletes the provider, and no job can sign in. First look which audiences the provider accepts today. Put all of them into `client_id_list`, also those of other pipelines. `aws sts get-caller-identity` must show this account. Then, in the new root:

```bash
# Purpose: let this root keep the provider that exists already.
# Common failure: an audience that is missing in client_id_list. The apply takes it out, and its pipeline can no longer sign in.
provider='<provider-arn>'
aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$provider" --query ClientIDList &&
terraform -chdir=admin/forge-provider import aws_iam_openid_connect_provider.gitlab "$provider" &&
terraform -chdir=admin/forge-provider apply   # say yes only if the plan changes this one provider in place and takes no audience out, never to "replace", "destroy" or "create"
```

Then take it out of the state of the set that owned it. This command opens the state of this set, with the bucket, Region and key from the day when you made the set. It lets the set forget the provider only if this state holds exactly the one that you have imported. In AWS, nothing changes:

```bash
# Purpose: the old owner forgets the provider, and the new root alone looks after it.
# Common failure: "Stopped". The bucket, the Region or the key belongs to another set, and nothing has changed.
provider='<provider-arn>'
(
set -o pipefail
if terraform -chdir=terraform/pipeline-trust init -reconfigure -lockfile=readonly \
  -backend-config="bucket=<state-bucket>" -backend-config="region=<state-region>" \
  -backend-config="key=<key-of-this-set>" -backend-config="use_lockfile=true" &&
  held="$(terraform -chdir=terraform/pipeline-trust state pull |
    jq -er '[.resources[] | select(.mode == "managed" and
      .type == "aws_iam_openid_connect_provider") |
      select((.module // "") == "" and .name == "forge") |
      .instances[] | select(.index_key == 0) | .attributes.arn] |
      if length == 1 and (.[0] | type) == "string" then .[0] else error("expected forge[0]") end')" &&
  [ "$held" = "$provider" ]; then
  terraform -chdir=terraform/pipeline-trust state rm 'aws_iam_openid_connect_provider.forge[0]'
else
  echo "Stopped: Terraform could not open this state, or it does not hold $provider at forge[0]" >&2
  exit 1
fi
)
```

If the old state does not hold `forge[0]` any more, somebody has moved the provider already. Then check that the new state holds it. If a state cannot be read, stop and find out why.

Only when the new state holds the provider, and the old one no longer does, set `oidc_provider_arn` for that set. Its next plan must neither delete nor create a provider. Try this move in a test account first.

If an audience is missing, `terraform/pipeline-trust/` stops and names it. So before you create a third set, add its name to the root of the provider.

#### When you retire a set

Remove its roles first, then take its name out of this root. After the last set, remove the root itself, before the bucket that holds its state ([the command](first-setup.md#remove-it-step-by-step)).

## 4. A new release of the shared code

New shared code goes to the test account first, and the other projects stay on their commit until it has worked there. If production has a repair that test does not have yet, first read [what to do then](../operations/test-to-production.md#the-shared-code):

1. Change and check the code in `platform/shared`.
2. In the test account's project, fetch and check out the reviewed shared commit:

   ```bash
   git -C shared fetch &&
     git -C shared checkout --detach "<full commit>"
   ```

   `git -C shared rev-parse HEAD` prints the full commit. Write it into every `ref` in `.gitlab-ci.yml`, and put this file and `shared` into the same commit of your project. The job `check` ends red if they do not match, because the pipeline file and the scripts would then be of different versions.

3. Merge when `check` is green, start a plan for a test cluster, read it and release apply. Then look whether verify is green and the applications on this cluster work.
4. After a green verify in test, do the same in the other projects. Each cluster gets the change with its next plan and apply.

## Keep many clusters alike

Each cluster has a plan of its own, and a person reads each of them. If the clusters hardly differ, these plans look alike, and you notice at once what does not belong there.

- Give a cluster a setting of its own only for a reason that you can name.
- Add a shared folder for the manifests that all clusters have in common, with a subfolder for each version ([`test-to-production.md`](../operations/test-to-production.md#the-content-of-the-cluster)).
