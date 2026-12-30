# After the first cluster: growth, upgrades, people and production

This page shows how you scale, upgrade, recover and hand over a cluster after its first day. Try each procedure on a test cluster before production depends on it, because some steps cannot be undone, for example an OpenShift upgrade. [`demonstrated.md`](../design/demonstrated.md#try-these-first-in-your-own-environment) names what to try first.

**Go straight to your question:** [workers](#workers-instance-types-and-tags), [a newer version of this example](#a-newer-version-of-this-example), [an OpenShift upgrade](#a-new-openshift-version), [a product team](#giving-a-cluster-to-a-product-team), [a lost state or a lost cluster](#backup-and-rebuild), [data from a snapshot](#data-from-a-snapshot), [GitLab, GitHub or the identity provider is down](#when-gitlab-github-or-your-identity-provider-is-down), [who gets the alerts](#who-notices-that-something-is-wrong) or [the audit log](#keep-the-audit-log-in-your-own-account).

## Workers, instance types and tags

You can change the number of workers in a pool at any time. For another instance type, you add a new pool and move the workloads there, so choose the type with care before you create the cluster.

- **More or fewer workers:** change `workers_per_zone` in `clusters/<name>/cluster.tfvars`, for example from 1 to 2 for six workers in three zones. Then merge, plan and apply. The plan also shows a change of the cluster itself, and the provider warns `Cluster replicas is create-only`. Both are normal, because this number counts only at the create, and Terraform changes the worker pools. Allow three to five minutes to go from three to six workers, and two to five to go back. "Apply complete" comes before a new node is ready, so verify gives the workers of the pools in `pools.tf` up to ten minutes. Rely on the new workers only when verify is green. If you have added a pool of your own, or verify runs while a node is still going away, it can be red although nothing is wrong. Then run it again some minutes later.
- **Take workers away in a quiet hour,** because some requests can fail for a few seconds, even if the application has two replicas and a PodDisruptionBudget.
- **More than six workers, or another instance type for a new cluster:** the *plan gate*, a program that checks each plan before a person reads it, refuses both, so that a typing mistake does not run up the bill. To allow more, raise `approved_max` or extend `approved_types` in `scripts/plan.sh`, and change the matching tests in `tests/lifecycle/` in the same merge request. `MAX_WORKERS` and `ALLOWED_INSTANCE_TYPES` can only lower these limits. On GitLab, export them in the pipeline file after the line with `scripts/gitlab-guard.sh`, because this guard refuses variables from the project's settings.
- **Another instance type for a running cluster:** Red Hat fixes the type when it creates a pool, so the plan gate refuses the change. Move to a second pool instead:
  1. Add the pool in `terraform/cluster/pools.tf` behind a variable that is empty by default, because all clusters share that file.
  2. Allow the new type in `scripts/plan.sh`, and raise the limit so that it covers both pools.
  3. Move the applications, and then make the first pools smaller. They keep at least one worker for each zone.
- **Removing a pool that you added** takes two changes, each reviewed. First set it to 0 workers, with autoscaling off, and apply. Red Hat then moves the pods away. Terraform does not wait for that, so check after the apply that the nodes are gone. Allow one or two minutes for one worker. If a pod finds no place, scale the pool up again. Then remove the pool from Terraform. The plan gate refuses to delete a pool that still has workers, so that a slip cannot stop running applications.
- **New or changed tags** take about two minutes to apply. The plan also shows `assume_role_policy` of all eight operator roles as "known after apply". Make sure that nothing but tags really changes.

## A newer version of this example

You can take over later fixes of this example without losing your own values, limits and worker pools. Your repository is a copy, so you decide when. The topmost version in `CHANGELOG.md` is yours. Take over only the difference between two versions, because whole files would overwrite what you changed:

```bash
# Purpose: put the difference between your version and the new one on a branch.
# Common failure: a file has a conflict. Then the last line has not run: resolve the conflict, add the file with git add,
# and run the last line alone. After a line "error:" with an empty git status, nothing has changed: read what it names.
example_url='<url-of-this-example>'
old='<your-version>'
new='<new-version>'
(
  set -euo pipefail
  git remote get-url example >/dev/null 2>&1 || git remote add example "$example_url"
  git fetch --no-tags example 'refs/tags/*:refs/tags/example/*'
  git switch -c "example-$new"
  git diff --full-index "refs/tags/example/$old" "refs/tags/example/$new" -- . ':!clusters/' | git apply --3way
  git diff "refs/tags/example/$old" "refs/tags/example/$new" -- clusters/
)
```

The example's tags get the beginning `example/`, so that they cannot be mistaken for your own versions. If the branch exists already, git changes nothing.

1. Solve the conflicts where you and the example changed the same lines. Keep the example's repair and put your own change on top of it. If you skip such a file, you miss the repair.
2. The last command compares the old and the new input file of the example cluster, and changes nothing. Copy only the lines that you need into the files of your own clusters. The update does not touch worker pools that you added, so take over by hand what `CHANGELOG.md` names for them.
3. Read `git diff HEAD`, above all for `scripts/plan.sh`. If you never changed the limits there, new ones arrive without a conflict.
4. Run `make check`. It stops at an input that your code does not know. But it does not know your own values, so it is also green if one got lost.
5. Merge. Plan the test cluster first and then every other cluster, because all share `terraform/cluster/`. Each plan must say "No changes", or show exactly what `CHANGELOG.md` names. Do not apply any other plan. If the cluster itself changes, the plan also lists outputs such as `api_url`, `current_version` and `state` as "known after apply". Terraform only reads these again after the apply, so they are no further change.

The pipeline applies only `terraform/cluster/`. If another folder under `terraform/` has changed, an administrator plans and applies it from a terminal. Never replace `terraform/state-bucket/` or `terraform/cost-guard/` as a whole: they can hold the only copy of their state, which Git ignores.

## A new OpenShift version

With these steps, your applications can stay available during an upgrade. Nobody can undo an upgrade once it runs. Red Hat upgrades the control plane and the worker pools separately, so you can choose a quiet hour for the workers, where the applications run. Upgrade the control plane first and the pools afterwards, never both together. A pool may be at most two minor versions behind ([Red Hat: upgrade the control plane](https://github.com/openshift/openshift-docs/blob/main/modules/rosa-hcp-upgrading-cli-control-plane.adoc)).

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
    classDef person fill:#b45309,stroke:#92400e,color:#fff,rx:8,ry:8
    classDef pipe fill:#1e40af,stroke:#1e3a8a,color:#fff,rx:8,ry:8
    classDef cloud fill:#047857,stroke:#065f46,color:#fff,rx:8,ry:8
    subgraph S1 ["Step 1, only for a new minor version"]
        direction LR
        A["Change channel"]:::person
    end
    subgraph S2 ["Step 2: the control plane"]
        direction LR
        B["Change<br/>openshift_version"]:::person
        C["Red Hat upgrades the<br/>control plane, starting<br/>after ten minutes"]:::cloud
        D["Wait until Red Hat's<br/>console shows the<br/>new version"]:::person
        B --> C --> D
    end
    subgraph S3 ["Step 3: the worker pools"]
        direction LR
        E["Change worker_<br/>openshift_version"]:::person
        G["Red Hat replaces<br/>every worker"]:::cloud
        H["Wait until all<br/>pools are done"]:::person
        E --> G --> H
    end
    subgraph S4 ["Step 4: when all upgrades are done"]
        direction LR
        I["One more<br/>plan and apply"]:::person
        J["The state learns the<br/>new versions, and<br/>verify is green"]:::pipe
        I --> J
    end
    S1 --> S2 --> S3 --> S4
```

*Each step of the person is a merge, a plan and an apply of its own. The pipeline orders the upgrade, and Red Hat carries it out.*

### Step 1, only for a new minor version: the channel

Change `channel` alone, for example to `stable-5.0`, then merge, plan and apply. RHCS provider 1.7.14 refuses `channel` and `openshift_version` in one apply, and the plan gate does not notice it. If you leave this step out, the next one passes its plan, and its apply stops with "not in the list of available upgrades".

This step upgrades nothing. Afterwards, `rosa list upgrade --cluster "<name>"` shows the versions to which the cluster can go now. Before the step, it knows only those of the old channel. So it can say "There are no available upgrades" although the next minor version is out. If your version is not in the list, set the old channel again in the same way, and try later.

### Step 2: the control plane

Change `openshift_version`, then merge, plan and apply. In the plan, read the line that begins with `Look:`. It names both versions, and nobody can take an upgrade back. The provider orders the upgrade for ten minutes later and returns at once. Follow it in Red Hat's console or with `rosa describe cluster`. Both show the old version until the upgrade is complete.

- If the apply stops because Red Hat asks for an acknowledgement, first check what you confirm with it, because nobody can take the upgrade back. Then set `upgrade_acknowledgements_for` to the new minor version, and merge, plan and apply again. Give only the first two numbers, in quotation marks: `"5.0"`. Terraform's message shows them without the marks, but an unquoted `5.0` would become `5`, and the plan refuses that.
- "No changes" in a new plan does not mean that the upgrade is done. Terraform also says it while the upgrade waits or runs, and when it has failed or was cancelled.
- Make no other change to the cluster in the meantime. If the upgrade ends between a plan and its apply, the apply can fail with "not in the list of available upgrades". Then make a new plan.
- To cancel the upgrade before it starts, set `openshift_version` back to the running version and apply. Once it runs, that apply fails with "a cluster upgrade is already in progress".
- After a cancelled upgrade, first apply the running version and then the new one. Any other change to the cluster, even a tag, also orders the upgrade again, without a word.

### Step 3, when the control plane is done: the worker pools

Set `worker_openshift_version` to the full version, for example `5.0.6`, then merge, plan and apply. This upgrades all pools in `pools.tf`, each again after ten minutes. They are upgraded at the same time. Each one gets a new worker before an old one goes, so you pay for one more worker in each pool meanwhile.

- Choose only a version that `rosa list upgrade --cluster "<name>" --machinepool "<pool>"` shows.
- The plan also shows `current_version` under "Changes to Outputs", because Terraform reads the control plane's new version for the first time. This changes nothing in the cluster.
- The pipeline is green long before the workers run the new version, because Red Hat replaces them afterwards. `rosa list machinepools --cluster "<name>"` shows the version of each pool.
- Keep `upgrade_acknowledgements_for` until all pools are done, because the pools need it too.
- As long as `worker_openshift_version` is not set, Terraform leaves the pools' versions alone. Once it is set, keep it. If you remove it while an acknowledgement is there, every apply fails with "Provider produced inconsistent result after apply" until the line is back. To remove both, take out `upgrade_acknowledgements_for` first and apply, then `worker_openshift_version`.
- To cancel a pool's upgrade before it starts, set `worker_openshift_version` back to the running version and apply. Removing the line cancels nothing.

### Step 4, when all upgrades are done: one more plan and apply

Do this also if the plan shows no change. Terraform's state then learns the new versions, and bootstrap and verify run. Until then, verify passes with a note if the cluster runs the version in Git or the one in the state. Any third version prints `WRONG`. While the cluster's own history does not call the version complete, verify says so in its last line and repeats the cluster's reason. Verify does not compare the versions of the pools; check them with `rosa list machinepools --cluster "<name>"`.

### How long an upgrade takes

Reserve about 40 minutes after the control-plane apply and 25 after the worker-pool apply for a small cluster. These estimates include the wait for Red Hat to start. With two replicas on different workers and a PodDisruptionBudget, an application can go on answering while its workers are replaced. With one replica, it can stop while it moves. Test this with your own application before you upgrade production.

### Which upgrades the plan gate refuses

The plan gate compares the new version with the live cluster, not with your last change, and stops a pool version that

- rises while the control plane still has to be upgraded, in this plan or an earlier one;
- is higher than the control plane's running version, down to the last number;
- is more than two minor versions behind the control plane, or would be after its upgrade;
- is lower than the pool's own version; if somebody upgraded a pool with `rosa`, bring `worker_openshift_version` up to that;
- is unknown or cannot be compared.

Without `worker_openshift_version`, the gate checks that an upgrade of the control plane does not leave the pools more than two minor versions behind. It also refuses to remove the line while an acknowledgement is in the state. It counts 5.0 as two minor versions after 4.22. That is the careful way, in case Red Hat still releases a 4.23. So pools of 4.22 may stay behind a control plane of 5.0, but not behind one of 5.1. It refuses every version that does not begin with 4 or 5. A pool that you add to `pools.tf` needs the lines `version` and `upgrade_acknowledgements_for` from the first pools.

### From 4.22 to 5.0

After 4.22 comes 5.0. Red Hat upgrades a hosted cluster [in place](https://github.com/openshift/openshift-docs/blob/main/modules/life-cycle-major-versions.adoc), with the same steps as for a minor version. A new version comes to the channel `fast-5.0` first and to `stable-5.0` later. For production, wait for the stable one. For hosted control planes in general, Red Hat documents that this upgrade moves existing workers [from RHEL 9 to RHEL 10](https://github.com/openshift/openshift-docs/blob/main/modules/hcp-dual-stream-about.adoc), unless the pool names another system. The page does not name ROSA. So look at the workers of your test cluster after the upgrade: `oc get nodes -o wide` shows their system. Then test everything that touches the nodes, such as drivers and security agents.

### What can look wrong during an upgrade

- If an apply job was killed during an upgrade, make sure that no job and no Terraform runs for this cluster any more. `rosa list upgrades --cluster "<cluster-name>"` shows whether the upgrade is ordered, running or done. If it does not answer clearly, wait and ask again. Then [remove the state lock](removing-a-cluster.md#a-create-that-was-cut-off), make a new plan, read it, and release it. The provider finds an upgrade that Red Hat has already and does not order a second one.
- At the next minor version, the plan for the control plane also shows changes of the pools, because the old acknowledgement goes. The pools are not upgraded by that.
- If verify cannot read the cluster, check from its runner whether the cluster's API answers and whether the sign-in works. For a private API, begin with the runner's network. Look at the cluster's version and state at Red Hat before you start verify again: a failed read is no reason to order another upgrade.

Try an acknowledgement and a cancelled upgrade on a test cluster first. The messages above are those of RHCS provider 1.7.14.

## A new channel of OpenShift GitOps

OpenShift GitOps takes its patch releases by itself, and you decide when its next minor version comes. Change `channel` in `bootstrap/openshift-gitops.yaml` (the example has `gitops-1.22`) and merge. All clusters share this file. So start a pipeline for each cluster and release its plan, even if Terraform reports no changes, because bootstrap makes this change. Bootstrap can be done before the new Operator starts, while the old one is still healthy. So look at `oc get csv -n openshift-gitops-operator` some minutes later, until the new version says `Succeeded`. Argo CD stays `Synced` meanwhile.

## Production in an account of its own

Give production its own AWS account. [AWS recommends](https://docs.aws.amazon.com/whitepapers/latest/organizing-your-aws-environment/design-principles-for-your-multi-account-strategy.html) this separation, because a role in one account has no rights in the other unless somebody grants them there. So check that no role and no resource in the production account trusts a role of test. Red Hat has rights of its own, so [limit these too](test-to-production.md#red-hats-side-of-the-separation). The price is a second setup, because each account needs:

- its own state bucket, its own set of the pipeline's three AWS roles (plan, deploy and access) and its own pair of Red Hat service accounts;
- its own GitLab project or GitHub repository, because the pipeline file (or GitHub's variables) names one account, one bucket and one set of roles, and the deployers are chosen for each GitLab project or GitHub repository.

One billing alarm is enough if one account pays for both. If each account gets a bill of its own, make an alarm in each. When production starts, raise the limit above a normal month, in the folder that holds the alarm's state: `terraform -chdir=terraform/cost-guard apply -var="monthly_limit_usd=<limit>"`. Otherwise, the normal cost of production keeps the alarm on, and nobody notices a real problem. A forgotten test cluster hardly shows in this sum, so give the test account an [AWS budget](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-managing-costs.html) of its own.

Every change goes through a test account first and then to production. [`test-to-production.md`](test-to-production.md) shows which settings differ between the two, and how a new version, shared code or the cluster's content moves from one to the other.

## More than four clusters, or several AWS accounts

One set of the pipeline's three AWS roles serves at most four clusters. Before you add a fifth cluster or another AWS account, read [`several-accounts.md`](../setup/several-accounts.md).

Keep manifests that all clusters need in one common folder [with a subfolder for each version](test-to-production.md#the-content-of-the-cluster). Otherwise a change reaches production and test at the same moment.

A fix in the shared code goes to test first and then to [one project after the other](../setup/several-accounts.md#4-a-new-release-of-the-shared-code). A new OpenShift version is a change in each cluster's own file. Twenty clusters mean twenty plans to review, so keep the differences between clusters small.

## Giving a cluster to a product team

Settle three points before the team starts, and it can work on its own, without an administrator's rights and without a way into another team's namespaces:

1. **Who signs in:** connect your organization's identity provider, give rights to groups and not to single people, and keep `cluster-admin` rare. A cluster that was created without an administrator's password (the setting `sign_in`) accepts the sign-ins of one service only, so people can sign in there only through a [GitLab server of your own](../setup/sign-in-without-a-password.md#how-people-get-in). Each person needs a binding of their own, because the cluster does not know GitLab's groups.
2. **What a team may change:** give each team a folder or repository of its own, and an Argo CD `AppProject` that lists its namespaces and kinds of resources. The example's one Application uses the project `default`, which allows everything. An Argo CD instance for each team is the stricter way ([when to choose which](../design/argo-cd-and-tekton.md#decide-what-argo-cd-may-do)). These two objects, together with the team's namespace in the cluster's `gitops/` folder, let the team "shop" deliver from its own repository. The namespace needs the label that the comment below names. If the folder has a `kustomization.yaml`, name each new file there. If you make one now, also name the files that are in the folder already, or Argo CD deletes their objects:

   ```yaml
   # Purpose: what Argo CD may deliver for the team "shop", and the Application that does it.
   # Common failure: "namespace shop-web is not managed". Give the namespace the label
   # argocd.argoproj.io/managed-by: openshift-gitops, so that this Argo CD may write into it.
   apiVersion: argoproj.io/v1alpha1
   kind: AppProject
   metadata: {name: shop, namespace: openshift-gitops}
   spec:
     sourceRepos: ["https://gitlab.example.com/shop/deploy.git"]
     destinations: [{server: https://kubernetes.default.svc, namespace: shop-web}]
     clusterResourceWhitelist: []      # nothing outside namespaces
     namespaceResourceBlacklist:       # the platform team keeps these two
       - {group: "", kind: ResourceQuota}
       - {group: "*", kind: RoleBinding} # OpenShift serves this kind in two groups
   ---
   apiVersion: argoproj.io/v1alpha1
   kind: Application
   metadata: {name: shop-web, namespace: openshift-gitops}
   spec:
     project: shop
     source: {repoURL: "https://gitlab.example.com/shop/deploy.git", targetRevision: main, path: web}
     destination: {server: https://kubernetes.default.svc, namespace: shop-web}
     syncPolicy: {automated: {prune: true, selfHeal: true}}
   ```

   Keep the team out of the namespace `openshift-gitops`, because an Application there could name the project `default`. If the team's repository is private, Argo CD needs a read-only credential for it too, and bootstrap passes on only the platform's own. Let an Operator that reads AWS Secrets Manager make a Secret in `openshift-gitops`, with the label `argocd.argoproj.io/secret-type: repository` and the keys `type: git`, `url`, `username` and `password`. One that you make by hand is gone after a rebuild. Try the limit once: with a ConfigMap for another namespace, the sync must fail with the message `namespace <name> is not permitted in project 'shop'`.

   **One refused file holds up everything else of the team,** but not the platform's own Application, which stays `Synced`. Usually nothing from the same commit arrives, and Argo CD tries this commit five more times. That takes about five minutes, and the repaired commit comes only afterwards. So let the team see the state of its own Application:

   ```yaml
   # Purpose: the team's group may read its own Application, and nothing else in this namespace.
   # Common failure: a right to change it. The team could then name another project and leave its limits.
   apiVersion: rbac.authorization.k8s.io/v1
   kind: Role
   metadata: {name: shop-web-state, namespace: openshift-gitops}
   rules:
     - {apiGroups: [argoproj.io], resources: [applications], resourceNames: [shop-web], verbs: [get]}
   ---
   apiVersion: rbac.authorization.k8s.io/v1
   kind: RoleBinding
   metadata: {name: shop-web-state, namespace: openshift-gitops}
   roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: shop-web-state}
   subjects: [{apiGroup: rbac.authorization.k8s.io, kind: Group, name: shop}]
   ```

   The team then reads the message with `oc get application shop-web -n openshift-gitops -o jsonpath='{.status.operationState.message}'`.

   When a team starts, its folder comes first, and then the Application, or both in one merge. An Application without its folder says `Unknown` and `app path does not exist`, and verify may be green all the same, because it looks only at the *root Application*, the one that bootstrap creates for the whole cluster.

   When a team leaves, take its Application and its namespaces out of Git together. If only the Application goes, its objects stay in the cluster, and nobody manages them any more.
3. **The administrator's password** cannot be changed after the create. It stays in Terraform's state and in AWS Secrets Manager, because bootstrap and verify use it. Let few people read the two, or choose the sign-in without a password before the create ([`sign-in-without-a-password.md`](../setup/sign-in-without-a-password.md)).

## Backup and rebuild

You can build a lost cluster again from Git. The data of your applications needs a backup of your own:

| What | Who keeps it | Your part |
|---|---|---|
| The control plane | Red Hat runs it in its own account | None in this repository |
| The cluster's definition and configuration | Git and the versioned state bucket | Protect both; old versions of the state are kept for 90 days |
| Data of applications | [You](https://docs.aws.amazon.com/rosa/latest/userguide/rosa-responsibilities.html) | A backup of your own, for example with OpenShift API for Data Protection, and a test of the restore |
| A GitLab server of your own | You | [`running-gitlab-ce.md`](../setup/running-gitlab-ce.md) |

### If the state is damaged or gone

The cluster keeps running, and the plan job ends red. If the state is damaged, Terraform names its format. If it is gone, Terraform would plan a second cluster. So the job asks Red Hat for the name first, prints the cluster that is there already, and keeps no plan. The apply job asks once more. A person with an AWS sign-in of their own brings back the last good copy, because the pipeline's roles cannot list old versions:

```bash
# Purpose: bring back an earlier copy of one cluster's state.
# Common failure: doing it while a job runs. First see that no pipeline for this cluster is active.
region='<state-region>'
bucket='<state-bucket>'
owner='<aws-account-id>'
key='clusters/<cluster-name>/terraform.tfstate'
aws s3api list-object-versions --region "$region" --expected-bucket-owner "$owner" \
  --bucket "$bucket" --prefix "$key" \
  --query "[Versions[?Key=='$key'], DeleteMarkers[?Key=='$key']][].[VersionId,IsLatest,LastModified,Size]" --output text
```

Each line shows a version, whether it is the current one, its time and its size. A line without a size (`None`) is a delete marker: somebody has deleted the state at that time. The markers stand after all versions, so go by the time and not by the order. Stop if the list fails or is empty. Otherwise choose the version that the last good apply or destroy of this cluster has written; the time in its log helps you to find it. If you cannot tell which one that is, do not copy any yet. Write down the version that you take and the one that is current now, so that you can go back:

```bash
version='<version-id-from-the-exact-key>'
aws s3api copy-object --region "$region" --expected-bucket-owner "$owner" \
  --expected-source-bucket-owner "$owner" --bucket "$bucket" --key "$key" \
  --copy-source "$bucket/$key?versionId=$version"
```

The answer names a new `VersionId`. Run the list again: this version must now be the current one. Then start a new pipeline and read its plan. "No changes" and the cluster's ID in the state, the same as at Red Hat, show that it was the right copy. Release nothing if the job names the cluster again, or if the plan wants to create something that exists: the copy is probably too old, and a newer one may fit. If it wants to replace or delete something, find out what has changed since that copy before you try another.

### If the cluster itself is gone

The way is the same whether Red Hat still lists the cluster or not:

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
    classDef person fill:#b45309,stroke:#92400e,color:#fff,rx:8,ry:8
    classDef pipe fill:#1e40af,stroke:#1e3a8a,color:#fff,rx:8,ry:8
    subgraph BEFORE ["Before you remove anything"]
        direction LR
        B["Check that the data<br/>can be restored"]:::person
        Q["Does Red Hat still<br/>list the cluster?"]:::person
        D["1 If so, turn delete<br/>protection off"]:::person
        B --> Q --> D
    end
    subgraph REST ["Remove what is left"]
        direction LR
        X["2 Destroy job removes<br/>what is left in AWS<br/>and in the state"]:::pipe
        L["3 Look yourself whether<br/>the old cluster is gone"]:::person
        X --> L
    end
    subgraph AGAIN ["4 Create the cluster again"]
        direction LR
        N["Plan and apply:<br/>new ID,<br/>new addresses"]:::pipe
        I["Give the roles of your<br/>workloads the<br/>new issuer"]:::person
        V["Bootstrap and verify:<br/>content from Git"]:::pipe
        T["Bring back the data<br/>of the applications"]:::person
        N --> I --> V --> T
    end
    BEFORE --> REST --> AGAIN
```

*The numbers match the steps below.*

Before you remove anything, check that the data of your applications can be restored from the backup, because the destroy can delete their disks for good. If a disk has no backup, make [a snapshot](#data-from-a-snapshot) of it first. Then ask Red Hat whether it still has the cluster:

1. **Red Hat still lists it:** switch its delete protection off with a merge, a plan and an apply. If the cluster is not ready and the provider refuses, use `rosa edit cluster --cluster "<cluster-id>" --enable-delete-protection=false`, and read the setting with `rosa describe cluster` afterwards. **Red Hat does not list it any more:** leave the protection as it is. Terraform would propose a new cluster while the old pools are still in the state, and the plan gate refuses that.
2. **Run the destroy job, and never skip it.** Terraform forgets a deleted cluster, but keeps its worker pools in the state. The next plan then fails at the gate. Without the gate, the apply would create a cluster that you pay for, and then fail with "Attribute cluster, cannot be changed". Only if that has happened already, take the old pools out of the state. First make sure that the state names the new cluster and that the lost one is gone at Red Hat. Then run this command, and plan and apply again:

   ```bash
   # Purpose: Terraform forgets the pools of a cluster that no longer exists. It deletes nothing.
   # Common failure: the folder still points to the cluster that somebody used last. Without the first command,
   # a healthy cluster's pools leave its state.
   terraform -chdir=terraform/cluster init -reconfigure -lockfile=readonly \
     -backend-config="bucket=<state-bucket>" -backend-config="region=<state-region>" \
     -backend-config="key=clusters/<cluster-name>/terraform.tfstate" -backend-config="use_lockfile=true" &&
     terraform -chdir=terraform/cluster state rm rhcs_hcp_machine_pool.workers
   ```

   If the state does not hold this address, the pool is gone already and there is nothing to do. If the state cannot be read, stop and find out why.

   The destroy prints `Cannot delete machine pool ... Cluster ... not found`; ignore this warning, because the pools went with the cluster.
   On OpenShift 4.22, expect that this job ends red, because the service can leave one security group behind ([`removing-a-cluster.md`](removing-a-cluster.md)). If its log names only this group, and volumes or snapshots, go on. These can hold your applications' data: keep them until you have restored it.
3. **Start the new plan only when the old cluster is really gone.** Allow about 25 minutes if Red Hat no longer lists it, and about 30 if the job has to remove it first. Then look yourself: Terraform's state is empty, Red Hat no longer lists the cluster, and the check for leftovers, run with the old cluster's ID, names nothing that you cannot explain ([how](removing-a-cluster.md#who-can-say-that-a-cluster-is-gone)). Neither GitLab nor GitHub makes sure of this for you, because a queue lets the next job start also after a failed destroy. If a new cluster of the same name exists too early, the check for leftovers finds its resources.
4. **Create the cluster again:** if you switched delete protection off, switch it on again with a merge. Then run plan and apply. When the cluster exists, give the AWS roles of your workloads its new issuer (below). Bootstrap follows by itself. If it fails because an application still waits for its role, run it again. At the end, bring back the data of the applications ([from a snapshot](#data-from-a-snapshot), for example). The network, the account's roles, the secrets and the pipeline's roles must still be there.

The new cluster has a new ID, new addresses and a new administrator's password. With `sign_in`, it gets a new temporary administrator instead, and its first bootstrap runs only in the pipeline. If GitLab or GitHub is gone too, bring that back first.

### The AWS roles of your workloads

Their trust policies must name the OIDC issuer of the new cluster, so change them yourself. Terraform builds the cluster's own operator roles again. All other roles that a pod takes, for example those of an application, of External Secrets or of the backup, trust the old cluster's OIDC provider, and AWS refuses them on the new one. So keep these roles in a Terraform configuration of their own, with the ARN and the address of the OIDC provider as inputs. Apply it after the create and before you restore the data. `rosa describe cluster --cluster "<name>"` shows the address, and the ARN is `arn:aws:iam::<account-id>:oidc-provider/<address without https://>`. Their trust policies name `openshift` as the audience ([how](../design/argo-cd-and-tekton.md#give-an-application-its-own-aws-role)). Test it when you practice the rebuild, because Argo CD shows such an application as synced although it cannot reach AWS.

**Two more things belong to the old cluster,** so do them again as soon as the new one exists: attach your additional security group to the new PrivateLink endpoint, if your runner needs one ([how](../setup/network-prerequisites.md#also-for-a-private-api)), and name [the contacts for Red Hat's messages](#who-notices-that-something-is-wrong). Without the group, bootstrap cannot reach a private API, and with `sign_in` you have four hours for it.

**When a new cluster replaces a running one,** let these roles trust both OIDC providers until the old cluster is gone. Its applications still use the old one, and without it they lose AWS while they serve your users.

### How long a rebuild takes, and what comes back

Allow an hour and a half, from the pipeline or from a terminal, and measure it on a test cluster before you promise a time. The restore of your data comes on top. Plan with these values if somebody has deleted the cluster outside the pipeline. Each column stands for one rebuild only, so your own can differ:

| Step | Minutes, from the pipeline | Minutes, from a terminal |
|---|---|---|
| Red Hat removes the old cluster; its name is not free before that | 25 | 26 |
| Destroy of what is left. If Red Hat no longer shows the cluster, destroy asks again for ten minutes, to be sure that it is really gone. If something stays in AWS, its last check waits another ten | 24, with both waits | 14, and 10 more if something stays in AWS |
| Plan | 2 | in the line above |
| Apply: the new cluster, at once at the version in its file | 19 | 18 |
| Bootstrap, and in the pipeline also verify | 5 | 2 |
| Between the jobs: a person reads the plan and releases the jobs, and runners start | 13 | - |
| An application, by hand | - | 1 |
| **In all** | **88** | **61, or 71 with both waits** |

- **Back by itself, from Terraform and Git:** the OpenShift version, the worker pools, the OpenShift GitOps Operator and everything that Argo CD manages.
- **To install by hand:** everything that is not in Git, such as an application or OpenShift Pipelines that somebody installed by hand.
- **Not back:** the applications' data and the old addresses.

So keep everything that you need in Git, and test the backup of your data.

### Data from a snapshot

Restore a volume from its snapshot in the new cluster's AWS account and Region. Copy the snapshot there first if your backup service keeps it elsewhere (`aws ec2 copy-snapshot`).

If there is only the disk itself, for example one with the policy `Retain`, make a snapshot of it. If an application still writes to the disk, stop it first or take its own backup, because such a snapshot is like a disk after a power cut. If a key of your own encrypts the disk, the storage driver of the new cluster needs the right to use this key. This command lists the lost cluster's disks, with the namespace and the name of the claim to which each one belonged:

```bash
# Purpose: find the disk of an application when the cluster can no longer say it. It changes nothing.
# Common failure: the new cluster's ID. Take the lost one's, from the log of its last apply or destroy.
aws ec2 describe-volumes --region "<region>" --filters "Name=tag:api.openshift.com/id,Values=<lost-cluster-id>" --output json |
  jq -r '.Volumes[] | (.Tags | from_entries) as $tag | [.VolumeId, .Size, .CreateTime,
    $tag["kubernetes.io/created-for/pvc/namespace"] // "-", $tag["kubernetes.io/created-for/pvc/name"] // "-"] | @tsv'
```

Then make the snapshot:

```bash
# Purpose: a snapshot of a disk that has no backup, with the tag that the storage driver needs.
# Common failure: going on before it is complete. If the wait times out, repeat only the wait with the same snapshot ID.
snapshot="$(aws ec2 create-snapshot --region "<region>" --volume-id "<volume-id>" \
  --tag-specifications 'ResourceType=snapshot,Tags=[{Key=red-hat,Value=true}]' \
  --query SnapshotId --output text)" && echo "$snapshot" &&
  aws ec2 wait snapshot-completed --region "<region>" --snapshot-ids "$snapshot"
```

The storage driver may use only a snapshot with the tag `red-hat=true`, or with `red-hat-managed=true`, which the driver sets itself. That is how [AWS's policy](https://docs.aws.amazon.com/aws-managed-policy/latest/reference/ROSAAmazonEBSCSIDriverOperatorPolicy.html) for its role reads. A snapshot from the AWS console or a backup service often has neither, so set the first one:

```bash
# Purpose: the storage driver of the new cluster may use this snapshot.
# Common failure: another Region than the snapshot's. AWS then answers InvalidSnapshot.NotFound.
aws ec2 create-tags --region "<region>" --resources "<snapshot-id>" \
  --tags Key=red-hat,Value=true
```

Then sign in to the new cluster as administrator ([the command](#when-gitlab-github-or-your-identity-provider-is-down)), tell it about the snapshot, and ask for a disk from it:

```yaml
# Purpose: a new disk with the data of a lost cluster. Create it with "oc create -f".
# Common failure: a snapshot without the tag. "oc get volumesnapshot" still says that it is ready to use, but the claim
# stays Pending also after a pod uses it, and "oc describe pvc" shows UnauthorizedOperation.
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshotContent
metadata:
  name: orders-before-the-loss
spec:
  driver: ebs.csi.aws.com
  deletionPolicy: Retain   # the snapshot in AWS stays when this object goes
  source:
    snapshotHandle: <snapshot-id>
  volumeSnapshotRef:
    name: orders-before-the-loss
    namespace: <namespace>
---
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata:
  name: orders-before-the-loss
  namespace: <namespace>
spec:
  source:
    volumeSnapshotContentName: orders-before-the-loss
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: orders-restored
  namespace: <namespace>
spec:
  storageClassName: gp3-csi
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 10Gi   # at least the size of the old disk
  dataSource:
    apiGroup: snapshot.storage.k8s.io
    kind: VolumeSnapshot
    name: orders-before-the-loss
```

The disk is made when the first pod uses the claim, so `Pending` is normal before that. **Read the data with a pod of your own,** and delete this pod again, because only one machine can use the disk at a time.

**Then let the application use the disk.** Argo CD has already given it a new, empty one. What the application has written there since the rebuild is not on the restored disk, so keep its users out until the data is back.

- **A Deployment:** write the new claim into Git beside the old one, and in the same merge its name into the application. Leave `dataSource` out in Git. The claim in the cluster keeps its data. It must be `Bound` before the merge, which it is once your reading pod has used it, and must have the same volume afterwards. Plan for a short stop: the old pod ends before the new one can use the disk. After the next rebuild, a claim with this line would wait for a snapshot object that is not there.
- **A StatefulSet with `volumeClaimTemplates`** finds its disk by the claim's name, for example `data-orders-0`. Set it to 0 replicas in Git, and wait until its pods are gone. Make sure that this claim is the new cluster's empty one (`oc describe pvc` shows its age and its volume), delete it, create the claim above under exactly this name, and set the replicas back. If an Operator runs your database, restore it the Operator's way instead.
- **A database that refuses its files:** they still belong to the user number of the old namespace, and the new cluster [gives the namespace another one](https://github.com/openshift/openshift-docs/blob/main/modules/oadp-cluster-to-cluster-uid-and-gid-ranges.adoc). PostgreSQL, for example, does not start with files of another user. So keep the annotations `openshift.io/sa.scc.uid-range`, `openshift.io/sa.scc.supplemental-groups` and `openshift.io/sa.scc.mcs` of such a namespace in Git, while the old cluster still stands. The new cluster then uses the same numbers. If you have not kept them, `ls -ln` in your reading pod shows the old number. An administrator of the cluster can give the namespace this number, if all files have it and no other namespace has a range that contains it. This command lists the ranges, each as its first number and its size: `oc get namespaces -o custom-columns='NAME:.metadata.name,RANGE:.metadata.annotations.openshift\.io/sa\.scc\.uid-range'`. Then write `<number>/10000` into the first two annotations, leave the third as the new cluster made it, and start the database again. If you are not sure, restore the database from its own backup, because that does not depend on these numbers.

**Clean up when the application works with its data** and its owner agrees. If the application is a Deployment, take its first, empty claim out of Git, and prune deletes that disk. Let your backup save the new disk once, and look whether this backup can be restored, so that you never have only one copy of the data. Then delete the lost cluster's disk and the snapshot, because both go on costing money: `aws ec2 delete-volume --region "<region>" --volume-id "<volume-id>"` and `aws ec2 delete-snapshot --region "<region>" --snapshot-id "<snapshot-id>"`. Keep their IDs until then. The check at the end of the next destroy does not name a snapshot that has only the tag `red-hat`. To see what else is left of the lost cluster, run the check once with its ID: `scripts/left-behind.sh "<cluster-name>" "<region>" "<lost-cluster-id>"`. Its first list is what is left of the lost cluster. The second one, below the line that begins with "These carry the name", is your new cluster, because both have the same name: delete nothing from it. So this check takes its ten minutes here and ends red.

## When GitLab, GitHub or your identity provider is down

If one of them is down, you can still remove a cluster from a terminal, and sign in to a cluster without your identity provider.

### If GitLab or GitHub is down

You can destroy a cluster from a terminal ([`removing-a-cluster.md`](removing-a-cluster.md)). Plan and apply need the newest commit from the forge, so they have to wait. If a change cannot wait, for example more workers for a sudden load, make it in Red Hat's console or with the `rosa` CLI. As soon as the forge is back, write the same value into the cluster's file, then plan and apply. Until then, any apply takes the change back.

### If your identity provider is down

Sign in with the cluster administrator's secret in AWS Secrets Manager:

```bash
# Purpose: sign in as the cluster's administrator. The password is neither on the screen nor on a command line.
# Common failure: staying signed in. Run "oc logout" when you are done.
(
  set -eo pipefail
  secret="$(aws secretsmanager get-secret-value --region "<region>" --secret-id "rosa/<cluster-name>/admin" \
    --query SecretString --output text --no-cli-pager)"
  api="$(jq -er '.api_url | strings | select(length > 0)' <<<"$secret")"
  user="$(jq -er '.username | strings | select(length > 0)' <<<"$secret")"
  jq -er '.password | strings | select(length > 0)' <<<"$secret" | oc login "$api" --username "$user"
)
```

Few people should be able to read this secret; look at CloudTrail afterwards. On a cluster with `sign_in`, take a [temporary administrator from Red Hat](../setup/sign-in-without-a-password.md#when-the-pipeline-cannot-help) instead.

## Who notices that something is wrong

Set up alerts for failures between runs. The lifecycle pipeline reports only while it is running:

- **Red Hat has a message about the cluster,** such as a fault that you must repair or the end of a version. Red Hat sends it by mail [only to the cluster's owner](https://github.com/openshift/openshift-docs/blob/main/modules/sd-cluster-notifications.adoc), and here the owner is the deploy service account. So name at least two people as contacts, each with a Red Hat account in the same organization:

  ```bash
  # Purpose: Red Hat's messages about this cluster also reach people. Repeat it after a rebuild.
  # Common failure: a list with only the new name, because the command replaces the whole list.
  # Or "unknown flag": your rosa is older than 1.2.66.
  rosa edit cluster --cluster "<name>" --notification-contacts "<user-1>,<user-2>"
  ```

  Terraform can do the same with `rhcs_cluster_notification_contacts`. It then removes every contact that somebody added by hand.
- **The AWS bill reaches your limit:** the alarm of `terraform/cost-guard/`, once the billing alerts are on and the mail address is confirmed. Make sure that its mail arrives before you rely on it.
- **The quality gate turns red at night:** decide who must hear of it. On GitLab, set up a pipeline schedule and a notification. GitHub tells only the person who changed the schedule last.
- **Somebody changed the cluster outside Terraform:** start a plan by hand from time to time to see it. Read the plan, and do not release it. A plan does not show an upgrade that somebody else ordered, so also compare the version in `rosa describe cluster` with the one in Git.
- **Argo CD could not bring a change into the cluster:** no job reports it, because a merge of manifests starts only the quality gate, which does not look into the cluster. OpenShift GitOps has an alert for this, `ArgoCDSyncAlert`, which fires when an Application has been `OutOfSync` for five minutes. Allow ten minutes from the merge to the message. The Application still says `Healthy` in this time, because everything that runs already goes on running, so a look at its health is not enough. While Argo CD tries the refused commit again, the alert can also end and come back. So close the ticket only when the Application is `Synced` at the newest commit.
- **Argo CD cannot read Git any more,** for example because the repository's credential has expired, or because a firewall closes the way to your Git server. The cluster looks healthy, but no new commit reaches it. The status of the Application is then `Unknown`, so `ArgoCDSyncAlert` stays silent. The last sync still says `Succeeded`, because it is the old one. The reason stands in the conditions of the Application: `authentication required` for a credential, `failed to list refs` with a timeout for a closed way. The example therefore brings a second alert, `clusters/demo/gitops/argo-cd-reads-git.yaml`. Cause it once on a test cluster, so that you know whom it reaches. Do it only if no other cluster reads the same secret for Argo CD's sign-in, because everything that reads it would get the wrong password too. Put a wrong password into this secret, and run bootstrap, which ends red after 15 minutes. When the alert has come, put the right one back and run bootstrap again: the Application must be `Synced` at the newest commit, and the alert must end.

  ```yaml
  # Purpose: an alert when Argo CD can no longer compare this cluster with Git, for example because the
  # repository's credential has expired. OpenShift GitOps brings an alert only for "OutOfSync".
  # Common failure: no receiver in Alertmanager. The alert then shows only in the web console.
  apiVersion: monitoring.coreos.com/v1
  kind: PrometheusRule
  metadata:
    name: argo-cd-reads-git
    namespace: openshift-gitops
  spec:
    groups:
      - name: argo-cd-reads-git
        rules:
          - alert: ArgoCDCannotReadGit
            expr: argocd_app_info{namespace="openshift-gitops", sync_status="Unknown"} > 0
            for: 10m
            labels: {severity: warning}
            annotations:
              summary: Argo CD cannot compare the Application {{ $labels.name }} with Git
              description: New commits do not reach this cluster. The conditions of the Application name the reason, for example an expired credential or a folder that is not in the repository.
  ```

  Argo CD notices the fault within a few minutes, and the alert follows ten minutes later. So allow twenty minutes. Everything that runs already goes on running in this time. Each Application has an alert of its own, so one cause can bring several messages.
- **Alerts inside the cluster,** also these two of Argo CD: they reach nobody until you name a receiver, for example your on-call service. The settings of the cluster's own Alertmanager are in the Secret `alertmanager-main` in the namespace `openshift-monitoring`, and with hosted control planes, they are [yours to configure](https://github.com/openshift/openshift-docs/blob/main/modules/rosa-policy-incident.adoc). Red Hat describes [how to change them](https://github.com/openshift/openshift-docs/blob/main/modules/monitoring-configuring-alert-routing-default-platform-alerts.adoc). Then test both alerts once, each with a fault of its own. Look whether your on-call service tells a person, and whether it also says that the fault is over. With Alertmanager's usual settings, this second message comes about five minutes after the repair. These lines send every alert whose name begins with `ArgoCD` to one service:

  ```yaml
  # Purpose: a person hears of it when Argo CD cannot bring a change into the cluster, or cannot read Git.
  # Put the route first in the list routes: of alertmanager.yaml in the Secret, and the receiver into its
  # list receivers:. Keep everything that stands there, and do it again after a rebuild.
  # Common failure: the route stands below another one that also fits. Alertmanager takes the first.
  route:
    routes:
      - receiver: platform-team
        matchers: ['alertname=~"ArgoCD.*"']
  receivers:
    - name: platform-team
      webhook_configs:
        - url: https://<your-on-call-service>/<path>
  ```

- **Somebody changed something inside the cluster:** Argo CD puts its own objects back, but it does not say who changed them. The audit log does, as the next part shows.

## Keep the audit log in your own account

The audit log says who did what in the cluster, and a copy in your AWS account is still there when the cluster is gone. You need it when somebody has changed an object by hand, or when an auditor asks who has read a secret.

Red Hat [forwards the control plane's logs](https://docs.redhat.com/en/documentation/red_hat_openshift_service_on_aws/current/observe-rosa_hcp_configure_log_forwarding_destinations) to CloudWatch or to an S3 bucket. CloudWatch fits if people search the log often, because its search is there at once. S3 costs less for a log that you keep for months and seldom read. For S3 you need three things:

1. **A bucket** in the cluster's Region, in a Terraform configuration that stays when the cluster goes. Let a lifecycle rule delete old files. Let only a few people read or delete them: the log names your users, and somebody who wants to hide a change would delete the log first.
2. **A bucket policy** that lets Red Hat's role write below the cluster's name, and nothing else:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [{
       "Sid": "RedHatWritesTheAuditLog",
       "Effect": "Allow",
       "Principal": {"AWS": "<the ARN of Red Hat's role, from the page above>"},
       "Action": "s3:PutObject",
       "Resource": "arn:aws:s3:::<bucket>/<cluster-name>/*",
       "Condition": {"StringEquals": {"s3:x-amz-acl": "bucket-owner-full-control"}}
     }]
   }
   ```

   If the bucket uses a KMS key of your own, the key's policy must also allow this role `kms:GenerateDataKey`.
3. **The forwarder.** To try it, sign in with `rosa` as somebody who may change the cluster, for example an administrator of your Red Hat organization. Write this file, and run `rosa create log-forwarder --cluster "<cluster-name>" --log-fwd-config="<file>"`:

   ```yaml
   # Purpose: Red Hat sends every request to the cluster's API into your bucket.
   # Common failure: "unknown command", because your rosa is older than 1.2.58.
   s3:
     s3_config_bucket_name: <bucket>
     s3_config_bucket_prefix: <cluster-name>
     groups: ["api"]
   ```

   To keep the log for good, let Terraform make the forwarder. First delete the one from your trial: `rosa list log-forwarders --cluster "<cluster-name>"` shows its ID, and `rosa delete log-forwarder --cluster "<cluster-name>" "<id>"` removes it. Then put the resource below into `terraform/cluster/`. All clusters share this folder, so the bucket comes from a variable, and the prefix is each cluster's own name. Set `audit_log_bucket` in the `cluster.tfvars` of each cluster whose log you want. First add `arn:aws:s3:::<bucket>/<cluster-name>/*` for each of them to `Resource` in the bucket's policy, because Red Hat's role may write nowhere else. After the apply, look into the bucket, because the cluster runs just as well without a log. Open several files, not only the newest: some hold only ordinary lines of the API server and no audit event. That is no fault. A rebuilt cluster has its forwarder from the first apply:

   ```hcl
   variable "audit_log_bucket" {
     description = "Bucket in the cluster's Region for the audit log. If it is not set, no log is forwarded."
     type        = string
     default     = null
   }

   resource "rhcs_log_forwarder" "audit" {
     count   = var.audit_log_bucket == null ? 0 : 1
     cluster = rhcs_cluster_rosa_hcp.this.id
     groups  = [{ id = "api" }]
     s3 = {
       bucket_name   = var.audit_log_bucket
       bucket_prefix = var.cluster_name
     }
   }
   ```

**To look something up,** load the files of the hour in question into a new folder. Their names contain the day and the hour in UTC. Load the next hour too: a file is written shortly after its requests, and the last line of a long request comes only when it ends. The search then shows only the requests that began in your hour. This answers the auditor's question from above:

```bash
# Purpose: who has read a Secret in this hour, and when. It changes nothing.
# Common failure: counting lines with 403 or 404 at the end. These requests were refused, or found nothing.
aws s3 cp "s3://<bucket>/<cluster-name>/" audit-log --recursive --exclude '*' \
    --include '*/<YYYYMMDD>-<HH>*' --include '*/<YYYYMMDD>-<next-HH>*' &&
  find audit-log -type f -name '*.gz' -exec gzip -dc {} + |
  jq -r --arg hour '<YYYY-MM-DD>T<HH>:' '.[].message | fromjson? | objects |
    select(.kind == "Event" and .objectRef.resource == "secrets" and (.verb | IN("get", "list", "watch"))) |
    select(.requestReceivedTimestamp // "" | startswith($hour)) |
    [.requestReceivedTimestamp, .user.username, .verb, .objectRef.namespace // "all",
      .objectRef.name // "all", .responseStatus.code] | @tsv' | sort -u
```

Most of the lines come from the cluster's own services. To leave these out, add `| grep -v $'\tsystem:'`. To find out who has changed an object, put `"create", "update", "patch", "delete"` in place of the three verbs, and the object's kind in place of `secrets`, for example `deployments`. Delete the folder afterwards, because it shows who works in your cluster and when.

A quiet cluster with two workers can write about 600 objects with 14 MB in half an hour. At that rate, a month costs about USD 4.80 for writes and storage if you keep one month of logs. Every request to the API is an entry in the log, so many users, Operators and controllers make it larger. Measure a day on your own cluster before you plan with it.
