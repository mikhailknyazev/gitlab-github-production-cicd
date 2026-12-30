# From test to production: environments, and the way of a change between them

This page helps you to choose your environments, and shows how a change goes from test to production. At the end, you find what has no way back, and how an urgent repair overtakes other changes. The examples call the two clusters `shop-test` and `shop-prod`.

## Choose your environments

Each environment should catch failures that your users cannot afford. Choose as few as possible, because each running cluster adds AWS cost and another plan to review:

- **A test cluster for the platform team:** here you try new versions, new settings and new shared code. No product team uses it, so nobody has to wait when something breaks. It can exist for a few days at a time.
- **Development for the product teams:** their developers work here every day. A fault of the platform stops all of them, so bring a change here only after the first cluster.
- **Staging:** it has the same settings as production and shows whether a change works with them. If you can afford only one permanent cluster below production, let it be like production.
- **Production:** the applications that your business depends on run here. Every change arrives here last, with a plan of its own and a second person's release.

Give production an AWS account and a project of its own, with the layout in [`several-accounts.md`](../setup/several-accounts.md). The lower environments can share one. Before you remove one environment for good, look at [what the others share with it](../setup/first-setup.md#if-another-environment-stays).

## What stays the same, and what differs

Test tells you something about production only as far as the two are alike. These differences make sense, and the table shows where you set each one:

| Setting | Test | Production | Where |
|---|---|---|---|
| AWS account, state bucket, AWS roles and Red Hat service accounts | their own | their own | [`several-accounts.md`](../setup/several-accounts.md) |
| Red Hat role of the deploy service account | OCM Cluster Provisioner | OCM Cluster Provisioner, OCM Cluster Editor and OCM Machine Pool Editor | Red Hat's console ([setup](../../README-example.md)); [why they differ](#red-hats-side-of-the-separation) |
| Who releases apply | the author of the change | a second person | a rule in your team, among the people who may merge into `main` ([`forge-settings.md`](../setup/forge-settings.md)) |
| Largest number of workers | low, for example 3 | what the load needs | `MAX_WORKERS` and `approved_max`, see below |
| Workers in each zone | 1 | enough for the load if a zone fails | `workers_per_zone` in `cluster.tfvars` |
| Delete protection | off, if the cluster has an end date | on, the default | `delete_protection` in `cluster.tfvars` |
| NAT gateways | one | one in each zone | your network ([`network-prerequisites.md`](../setup/network-prerequisites.md)) |
| End date | in a list or a timer | none | [`removing-a-cluster.md`](removing-a-cluster.md) |
| Version of the common content | the newest | the one that has run in test | `kustomization.yaml` in the cluster's `gitops/` folder |

These should be the same: the steps and scripts, the plan gate, the sign-in without stored keys, and the settings that are fixed when a cluster is created, such as `private` and `sign_in`. If production uses a proxy, give one lower environment a proxy too. Also leave the line `deployment_tier: production` in the pipeline file as it is, for test too. It does not say what the cluster is for: AWS uses it to recognize the jobs apply and destroy, and refuses them without it.

### A lower limit for test

With a low limit, a wrong number in the test cluster's file stops at the plan. `approved_max` in `scripts/plan.sh` is the highest number of workers for all clusters that use this code. `MAX_WORKERS` lowers it for some of them:

- **On GitLab, with one project for each account:** add an input to `ci/lifecycle.gitlab-ci.yml` in the shared project, beside `cluster`:

  ```yaml
      # Empty: the number in scripts/plan.sh counts.
      max_workers:
        default: ""
        regex: ^(0|[1-9][0-9]{0,2})?$
  ```

  Export it in `before_script`, after the line with `scripts/gitlab-guard.sh`, because the guard refuses this variable from the project's settings:

  ```yaml
      - export MAX_WORKERS='$[[ inputs.max_workers ]]'
  ```

  The test project then passes `max_workers: "3"` in its own `.gitlab-ci.yml`.
- **On GitLab, with both clusters in one project:** let the cluster's name decide, at the same place:

  ```yaml
      - case '$[[ inputs.cluster ]]' in *-test) export MAX_WORKERS=3 ;; esac
  ```

- **On GitHub:** set the repository variable `MAX_WORKERS` in the copy for test.

If production needs more than six workers, raise `approved_max` itself ([how](day2-and-production.md#workers-instance-types-and-tags)).

### Red Hat's side of the separation

Limit the Red Hat rights of test too. An [OCM role](https://docs.redhat.com/en/documentation/openshift_cluster_manager/1-latest/administer-con_configuring_user_access_clusters) that a [service account](https://docs.redhat.com/en/documentation/red_hat_hybrid_cloud_console/1-latest/administer-con_ciam_svc_acct_intro) gets through a group counts for all clusters of your Red Hat organization, whichever AWS account they are in (Part 1 of the article has an example). Choose one of these ways to keep the pipeline for test away from production:

- **Fewer rights for test:** give its deploy service account only **OCM Cluster Provisioner**. Red Hat makes it the owner of each cluster that it creates, so it can change and delete these clusters, but no others. For this, all test clusters must come from this one service account, and it must get no further rights in another way, for example through a group or a role on a single cluster. Before you rely on it, let it create and destroy one test cluster, and check that it cannot change a cluster of another service account. Production's service account gets all three roles, so that a new one can take over the production clusters if you ever have to replace it. Both service accounts for test can still read production's settings at Red Hat, but no secret in AWS.
- **A second Red Hat organization that holds only the production clusters:** people and pipelines of test cannot even see them. In return, you manage users, subscriptions and support cases in two organizations. This fits when your company's rules do not let test see production.

## How each kind of change reaches production

There are three kinds of changes, and each reaches production in its own way: the settings of a cluster, the shared code of the pipeline, and the content that Argo CD installs. The first two need a plan and a release. For the content, the merge is already the release, because Argo CD installs it by itself in this example:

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
  "flowchart": {"nodeSpacing": 16, "rankSpacing": 34, "wrappingWidth": 300}
}}%%
flowchart TB
    classDef person fill:#b45309,stroke:#92400e,color:#fff,rx:8,ry:8
    classDef pipe fill:#1e40af,stroke:#1e3a8a,color:#fff,rx:8,ry:8
    classDef inside fill:#7c3aed,stroke:#5b21b6,color:#fff,rx:8,ry:8
    subgraph FILE ["Cluster settings"]
        direction LR
        A1["Try the change<br/>in the test<br/>cluster's file"]:::person --> A2["Make it in<br/>production's file"]:::person
    end
    subgraph CODE ["Shared pipeline code"]
        direction LR
        B1["Test the new<br/>commit"]:::person --> B2["Pin it in<br/>production's<br/>project"]:::person
    end
    subgraph INFRA ["Both: plan and release"]
        direction LR
        P["Merge and plan"]:::person --> REVIEW["Compare the plan<br/>with the tested one"]:::person --> OK["A second person<br/>releases it"]:::person --> APPLY["Apply"]:::pipe
    end
    subgraph CONTENT ["Content of the cluster"]
        direction LR
        C1["Test the new<br/>version"]:::person --> C2["Name it in production's<br/>folder and merge"]:::person --> D["Argo CD<br/>installs it"]:::inside
    end
    FILE --> INFRA
    CODE --> INFRA
    INFRA ~~~ CONTENT
```

*Only the content reaches production without a plan and a release.*

### The cluster's own file

Before you change production's file, compare it with the one from test. So you see each setting that nobody has tested:

```bash
# Purpose: show every setting in which the production cluster differs from the test cluster.
# Common failure: a difference that nobody can explain. Find its reason before you go on.
diff clusters/shop-test/cluster.tfvars clusters/shop-prod/cluster.tfvars
```

If the clusters are in two projects, clone both side by side and give the path into the other one. These may differ: the values from the table above, the names, the subnets, the deploy role in `creator_arn`, and the change itself. In two Regions, the Region, its zones and the address range differ too. The job `check` in [`several-accounts.md`](../setup/several-accounts.md#2-make-a-project-for-an-account) finds a Region or a role that somebody copied from the other project.

A new minor version of OpenShift takes three changes and one last plan and apply ([`day2-and-production.md`](day2-and-production.md#a-new-openshift-version)). Do all of them on the test cluster before you begin with production. Then change production's channel, and check with `rosa list upgrade --cluster shop-prod` that Red Hat still offers the version that you have tested, with all three numbers. If it offers only a newer one, try that in test first.

### The shared code

All clusters share the Terraform code, the scripts and the pipeline files, and each account's project names the exact commit of them that it uses. So production stays on the version that has worked in test until its own project takes a newer one. Before you do that, compare the two commits:

```bash
# Purpose: list what test already uses of the shared code and production does not. Run it in production's project,
# with the test project cloned beside it as ../account-test. Both must be up to date with their "main".
# Common failure: a long list. Then move production more often, in smaller steps.
(
  set -e
  new="$(git -C ../account-test ls-tree HEAD shared | awk '{print $3}')"
  git -C shared fetch origin
  git -C shared merge-base --is-ancestor "$new" origin/main ||
    { echo "Stop: nobody has merged this commit in the shared project." >&2; exit 1; }
  git -C shared merge-base --is-ancestor HEAD "$new" ||
    { echo "Stop: production has a change that test does not have." >&2; exit 1; }
  git -C shared log --oneline "HEAD..$new"
  git -C shared diff "HEAD..$new" -- terraform scripts ci bootstrap Makefile
  echo "Test uses $new"
)
```

If the block stops, leave production as it is. After an urgent repair in production, for example, bring the repair to test first. Otherwise test's commit would take it away again.

To take the commit over, make a branch in production's project. There, do step 2 of [a new release of the shared code](../setup/several-accounts.md#4-a-new-release-of-the-shared-code), with the commit from the last line. Then open the merge request. If test has already moved on to newer code, take the commit that you have tested.

**Test and production in one project** are less work: each cluster has its folder, and both use the same shared code. In return, a merge makes new code available to production's next run at once, and only an agreement in your team protects production: few people may start its runs, and they wait until test has passed at exactly this commit. If that is too weak for you, use two projects. On GitHub, each environment has a repository of its own, and you [take over the same tested version](day2-and-production.md#a-newer-version-of-this-example) with a merge in each.

### The content of the cluster

Argo CD installs merged content without a plan and without a second person. So do not let test and production read the same folder. Keep one folder for each version of the common content:

```text
common/
  v1/                      kustomization.yaml and the manifests
  v2/                      a copy of v1 with the change
clusters/
  shop-test/gitops/        kustomization.yaml names ../../../common/v2
  shop-prod/gitops/        kustomization.yaml names ../../../common/v1
```

```yaml
# clusters/shop-prod/gitops/kustomization.yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../../common/v1 # change it to v2 when v2 has run in test
  - console-notification.yaml # what only this cluster has
  - argo-cd-reads-git.yaml # the example's own alert
```

Argo CD recognizes the `kustomization.yaml` by itself, so `root-application.yaml` stays as it is. From then on, Argo CD installs only what this file names. List every other file of the folder there as well, because prune otherwise deletes its objects. The path `../../../common` works inside one repository. If production has a project of its own, that project has a folder `common/` too. Its merge request then copies the new version from the test project, and this shows whether both are the same:

```bash
# Purpose: show that production gets the version of the content that has run in test. No output means equal.
# Common failure: a file that somebody has changed in one project only. Copy the folder again.
diff -r ../account-test/common/v2 common/v2
```

#### See what a merge will change

Before the merge, look at what it will change in the production cluster. Compare what `main` describes today with what your branch describes:

```bash
# Purpose: show every object that this branch adds, changes or removes in production. Run it in production's project,
# on the branch of the merge request. It asks no cluster.
# Common failure: an object that stands only on the old side. With prune, Argo CD deletes it in the cluster.
(
  set -e
  git fetch origin main
  look="$(mktemp -d)"
  git worktree add --quiet --detach "$look/main" origin/main
  trap 'git worktree remove "$look/main" && rm -rf -- "$look"' EXIT
  oc kustomize "$look/main/clusters/shop-prod/gitops" >"$look/before.yaml"
  oc kustomize clusters/shop-prod/gitops >"$look/after.yaml"
  if diff -u "$look/before.yaml" "$look/after.yaml"; then
    echo "Nothing changes in the cluster."
  else
    result=$?
    [ "$result" -eq 1 ] || exit "$result"
  fi
)
```

The first time, `main` has no `kustomization.yaml` in this folder yet, and the command stops. Then compare the files in the folder with the list in your new `kustomization.yaml` by hand, because prune deletes what the list leaves out.

Never change a version that a production cluster uses. Make a new one instead. No job waits for a person here, so let a second person read this comparison and merge. Look at the Application in Argo CD afterwards. Delete an old folder when `git grep -n common/v1 clusters/` finds nothing any more.

#### Protect namespaces and volumes from prune

If the file of a namespace or a volume disappears from Git, Argo CD deletes the object with everything in it. Give each one this annotation, and Argo CD waits until a person confirms the deletion:

```yaml
metadata:
  annotations:
    argocd.argoproj.io/sync-options: Prune=confirm
```

A person confirms it in Argo CD's web page, or with a command. On a cluster with [`sign_in`](../setup/sign-in-without-a-password.md), use the command: the web console has no sign-in for people there, and Argo CD's page needs one of its own.

```bash
# Purpose: see which objects Argo CD would delete. It is in the Application's status, and this changes nothing.
oc get applications.argoproj.io cluster-config -n openshift-gitops -o yaml
```

Only when each of these objects may go, confirm the deletion:

```bash
# Purpose: allow the deletion that Argo CD waits for.
# Common failure: confirming without a look. The namespace goes, with everything in it.
approved="$(date -u +%Y-%m-%dT%H:%M:%SZ)" &&
  oc annotate applications.argoproj.io cluster-config -n openshift-gitops --overwrite \
    "argocd.argoproj.io/deletion-approved=$approved"
```

**While Argo CD waits, nothing else of the same Application reaches the cluster,** neither the other changes of the same merge nor a later merge, and verify fails. So put a deletion into a merge request of its own, and confirm it soon. The approval counts only if it is newer than the sync that waits. So run the command after the merge; an old approval deletes nothing. After the approval, Argo CD goes on waiting until the object is really gone. A namespace that hangs in `Terminating` therefore holds back the next merge too.

If you want to keep the object after all, bring its file back in Git first. Argo CD still waits then, because it stays with the commit that it began with. Read the Application's operation before you end it. Send the patch only while that operation still runs:

```bash
# Purpose: end the sync that waits for a confirmation. Argo CD then starts again with the newest commit.
# Common failure: the file is not back on main yet. Argo CD then asks for the same deletion again.
oc patch applications.argoproj.io cluster-config -n openshift-gitops --type merge \
  -p '{"status":{"operationState":{"phase":"Terminating"}}}'
```

With `Prune=false`, Argo CD never deletes the object, and somebody has to do it by hand. Other changes arrive meanwhile, but the Application is not `Synced` until the object is gone, so verify fails and Argo CD's alert fires. So make sure that nothing needs it any more and delete it soon after the merge, or keep its file in Git. [Argo CD's sync options](https://argo-cd.readthedocs.io/en/stable/user-guide/sync-options/) describe `Prune=confirm` and `Prune=false`. Try it with something harmless on a test cluster first.

#### Let production's Operators wait for their update

With `installPlanApproval: Automatic` in its Subscription, an Operator takes each new version of its channel by itself, in test and production at the same time. Where production must wait, set `Manual` with a Kustomize patch in production's folder. After it has worked in test, a person approves the update in the web console, under the installed Operators, or with `oc`:

```bash
# Purpose: list the updates that wait. The column CSV names the Operators and their versions.
oc get installplans.operators.coreos.com -n "<namespace>"
```

```bash
# Purpose: approve one of them, by its name from this list.
# Common failure: approving an update that names more Operators than the one you have tested.
oc patch installplans.operators.coreos.com "<name>" -n "<namespace>" --type merge -p '{"spec":{"approved":true}}'
```

Until then, security repairs of this Operator wait too. The first installation also waits for a person, in a new cluster and after a rebuild, and bootstrap fails if it takes longer than 15 minutes. So approve it while bootstrap runs, or start this job again afterwards, with *Retry* on GitLab or *Re-run failed jobs* on GitHub.

**OpenShift GitOps itself** has its channel in `bootstrap/openshift-gitops.yaml`. This file belongs to the shared code, so a new channel reaches a cluster only with its next pipeline ([the steps](day2-and-production.md#a-new-channel-of-openshift-gitops)). New patch releases within the channel come by themselves, in test and production at the same time. Keep `Automatic` there, because with `Manual`, bootstrap would fail in every new cluster until somebody approves the installation.

**A stricter way for production:** Argo CD can follow [one commit instead of a branch](https://argo-cd.readthedocs.io/en/stable/user-guide/tracking_strategies/). Put the full commit into `targetRevision` in production's `root-application.yaml`. A merge then changes nothing in the cluster. To bring new content, merge it first, and merge the new commit into `targetRevision` afterwards. Then start a pipeline and release its plan, because only bootstrap applies this file. So the content of production waits for a release like everything else, at the price of a second merge and a pipeline. This holds only for the platform's own Application. The Application of [a team](day2-and-production.md#giving-a-cluster-to-a-product-team) has a `targetRevision` of its own, so put a commit there too if the team's content must wait.

## Bring one change to production

These steps make sure that production gets exactly what has worked in test, and that a second person knows what to expect. They fit the cluster's file and the shared code. For the content, the merge takes the place of steps 4 and 5:

1. **Release the change in test** and wait for a green verify. After an upgrade, also wait until `rosa describe cluster` names the new version and, if the workers were upgraded, until each pool has it. Verify can be green while an upgrade is still under way.
2. **Test the applications.** Verify looks at the nodes, the Operators, the version and Argo CD, but not at your applications. Then bring the change to development and staging in the same way, and let it run there through some working days with a normal load.
3. **Open the merge request for production.** On GitLab, save this text as `.gitlab/merge_request_templates/production.md`, and on GitHub as `.github/pull_request_template.md`:

   ```markdown
   ## What changes
   <for example: the control plane goes from OpenShift 4.22.27 to 5.0.6, step 2 of the upgrade>

   ## Where it has run
   <cluster, since when, link to the pipeline, the applications that were tested>

   ## What the production plan should show
   <the resources from the plan in test, for example rhcs_cluster_rosa_hcp.this>

   ## The way back
   <a revert, or "none, rebuild the cluster" for an upgrade>

   ## Who and when
   <who releases it, at which hour, who watches the applications>
   ```

4. **Shortly before the agreed hour, merge, make production's plan, and compare it with the one from test.** The lifecycle pipeline plans only what is on `main`. Download both job logs and compare the resources that they change:

   ```bash
   # Purpose: compare resource headings from two successful saved-plan logs.
   (
     set -euo pipefail
     work="$(mktemp -d)"
     trap 'rm -rf -- "$work"' EXIT
     for plan in test-plan production-plan; do
       sed $'s/\033\\[[0-9;]*[A-Za-z]//g' "$plan.log" > "$work/$plan.clean"
       grep -Eq 'Plan saved for .* in the state bucket\. SHA-256: [0-9a-f]{64}' "$work/$plan.clean"
       if ! grep -oE '# [^ ]+ (will|must|is tainted).*' "$work/$plan.clean" | sort > "$work/$plan.actions"; then
         echo "No comparable resource actions in $plan.log; read both plans directly." >&2
         exit 1
       fi
     done
     cat "$work/test-plan.actions"
     if diff -u "$work/test-plan.actions" "$work/production-plan.actions"; then
       echo "Resource headings match. Check the values in both plans."
     else
       result=$?
       [ "$result" -eq 1 ] || exit "$result"
       echo "Resource headings differ. Explain the differences before release."
     fi
   )
   ```

   The comparison stops if a log is missing or holds no saved plan. If a plan is meant to change nothing, read both logs yourself. Equal headings do not mean equal values, so read each change in both logs, with the old and the new version. The names and the number of pools may differ. A resource of another kind that appears only in production's plan has not been tested. Often it is an older change that never got its apply, or something that somebody changed by hand. Clear it up first, in a change of its own.
5. **The second person releases apply** with the checksum from production's plan, and somebody watches the applications. First this person looks whether the project, the AWS account, the Region and the cluster in the pipeline are production's. Merge nothing between this plan and its apply, because apply accepts only a plan from the newest commit.
6. **Go on to the next cluster** only when verify is green and an upgrade has reached its end, as in step 1. With many clusters, begin with the one that matters least.

## Plan ahead: what has no way back, end dates and urgent repairs

Agree on these points before production starts, because later there may be no time for it:

- **What you cannot take back:** a revert, a new plan and its release bring back settings, workers and shared code. An OpenShift upgrade has no way back once it runs. An Operator returns to an older version only if you remove it and install it again. If prune has deleted an object together with its data, such as a PVC, the data comes only from a backup. Give these changes the longest time in test, with your real applications, and try the rebuild of a cluster once ([`day2-and-production.md`](day2-and-production.md)).
- **Settings that are fixed when the cluster is created:** you cannot change the subnet, the private API, the encryption key or the sign-in without a password on a running cluster. Create a new test cluster with the setting. For production, create a new cluster beside the old one, move the applications, and then remove the old one.
- **Apply without a person in test:** the example waits for a person in every environment. In the lowest one, where a lost cluster costs you only an hour, you could let apply follow the plan by itself. This saves one step, but then nobody practices reading a plan. Keep the plan gate in any case.

### How long production can wait

Red Hat supports a minor version for [at least 16 months](https://github.com/openshift/openshift-docs/blob/main/modules/life-cycle-minor-versions.adoc) and writes 60, 30 and 15 days before the end to the cluster's owner and to the contacts that you have named ([how](day2-and-production.md#who-notices-that-something-is-wrong)). After that, it upgrades the control plane of the cluster to the next minor version by itself, but not the workers. If a fault of the cluster prevents the upgrade and nobody acts on the notices, Red Hat [may delete the cluster](https://github.com/openshift/openshift-docs/blob/main/modules/life-cycle-deletion.adoc) within 15 days.

The support of 4.22 ends on December 31, 2027. Begin with the next minor version in test some months before such a date. Even-numbered versions have six more months with *Extended Update Support*, which is [part of the ROSA subscription](https://github.com/openshift/openshift-docs/blob/main/modules/life-cycle-dates.adoc). For 4.22, set `channel = "eus-4.22"` in the cluster's file, in a change of its own. Try that on a test cluster first, and never use a `candidate` channel for production.

### An urgent repair

For a critical security fault, Red Hat can give you [two business days](https://github.com/openshift/openshift-docs/blob/main/modules/life-cycle-mandatory-upgrades.adoc) to install the repaired version, and otherwise upgrades the control plane itself.

So agree beforehand who can take a change through test and production within a day. Take the same way in a shorter time, with an hour on the test cluster. If production has to come first, make the same change in test on the same day. Otherwise the next change from test can take the repair away again.

If Red Hat has already upgraded the control plane itself, write that version into `openshift_version` in Git on the same day, then plan and apply. Until then a plan says "No changes" ([why](plan-and-apply.md#read-the-plan)), and a rebuild would ask for the old version, which Red Hat may not offer any more.

**If another change is still in test,** production must get the repair without the other change. This needs a project of its own for production, which still names the old commit of the shared code. With one project for both, production's plan also shows the shared code that is still in test.

1. **If the repair is in the cluster's own file,** change only this file in production's project, and go on with step 4.
2. **If it is in the shared code,** its `main` already holds the other change. Merge a revert of that change first, and then the repair.
3. Take this newest commit to production: run `git -C shared fetch origin`, set `new="$(git -C shared rev-parse origin/main)"`, and compare as in [The shared code](#the-shared-code). `git diff` must show only the repair.
4. Search the log of production's plan for the other change before you release it. It must not be there.
5. If you made a revert, revert it afterwards, so that test goes on with both changes.

### Agreed hours for the content

With a [sync window](https://argo-cd.readthedocs.io/en/stable/user-guide/sync_windows/), changes reach production only in the hours that you name. It belongs in the `AppProject` that the root Application uses, in this example `default`. Outside these hours, a merged change waits, and Argo CD does not repair drift either. The Application is then not `Synced`, so bootstrap and verify fail, and Argo CD's alert fires.

So merge shortly before the window opens, and run the cluster's pipeline while nothing waits.

**Set `manualSync: true` when you create the window,** so that a person can still start a sync, for an urgent repair or for a change of the window itself. The merge that opens the window waits too, so start one sync by hand after it. This sync brings everything that is merged, so look first at what else waits. Then run `oc patch applications.argoproj.io cluster-config -n openshift-gitops --type merge -p '{"operation":{"sync":{}}}'`. Without `manualSync`, a closed window also holds back the merge that would open it, and only a change of the `AppProject` by hand on the cluster helps.

To end the window, keep the file in Git with `syncWindows: []`. If the file goes, Argo CD deletes the project that its own Applications need. Try it on a test cluster first.

### Your first change

Bring a small change to production first, such as a new tag, before you do it with an upgrade. If your production is in another AWS account, read its first plan with special care, and look for values of the test account ([`demonstrated.md`](../design/demonstrated.md#move-a-change-from-test-to-production) shows which parts of this way work on real clusters).
