# Forge pipelines, Argo CD and Tekton: which tool does what

This page helps you to decide which tool does what. In short: the lifecycle pipeline with Terraform creates, changes and removes the cluster. Argo CD manages the content inside it. Tekton is an option for jobs that build or test inside the cluster. Let only one tool manage each object, because two tools would overwrite each other's changes.

## Pipelines and controllers

Only one of the two notices what somebody changes by hand, so it matters which of them looks after an object:

- **A pipeline (GitLab CI, GitHub Actions, Tekton)** runs a list of commands and ends. It fits builds, tests, creates and deletes. It does not see what somebody changes by hand between two runs.
- **A controller (Argo CD)** compares the cluster with Git again and again, and reports or corrects the difference, the *drift*. This is *GitOps*. It fits what stays: cluster configuration, Operators and workloads.

A pipeline that runs `oc apply` on every merge also takes its input from Git, but it corrects no drift between two merges.

## Why the lifecycle pipeline builds the cluster

Plan, apply and destroy work before the cluster exists, while it is broken and after it is gone, because they need only a runner that reaches GitLab or GitHub and the cloud.

## Argo CD: the cluster follows Git

With Argo CD, a merge is enough to change what runs in a cluster. Red Hat ships Argo CD as [OpenShift GitOps](https://docs.redhat.com/en/documentation/red_hat_openshift_gitops/1.22/discover-con_about_redhat_openshift_gitops). Bootstrap, the pipeline's job after apply, installs it and creates one `Application`, which connects a folder in Git with the cluster (the article's Part 6). Its settings let Git decide:

```yaml
# From clusters/demo/root-application.yaml
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

- **Automated sync:** a commit reaches the cluster without a click.
- **Prune:** what you remove from Git, Argo CD deletes in the cluster. Without this setting, it stays there.
- **Self-heal:** Argo CD takes back a change that somebody makes by hand. It acts a few seconds after it has seen the change.

So a lasting change to an object in this folder is a commit that went through a merge request. Argo CD does not touch what somebody creates beside these objects by hand. Bootstrap itself writes only the few objects in this picture, and one more for each of three settings: a shared project as a submodule, a certificate authority of your own, and the sign-in without a password.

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
    classDef pipe fill:#1e40af,stroke:#1e3a8a,color:#fff,rx:8,ry:8
    classDef inside fill:#7c3aed,stroke:#5b21b6,color:#fff,rx:8,ry:8
    subgraph START ["Get Argo CD into the cluster"]
        direction LR
        S["Read the sign-in<br/>from AWS and<br/>sign in"]:::pipe
        R["Wait for two<br/>Ready workers"]:::pipe
        O["Write Namespace,<br/>OperatorGroup<br/>and Subscription"]:::pipe
        A["The GitOps Operator<br/>starts Argo CD"]:::inside
        S --> R --> O --> A
    end
    subgraph HAND ["Hand over the content"]
        direction LR
        C["For a private repository:<br/>write its credential<br/>as a Secret"]:::pipe
        X["Write one<br/>Application"]:::pipe
        F["Argo CD reads the<br/>cluster's folder in Git<br/>and installs it"]:::inside
        Q["Wait for Synced,<br/>Healthy and<br/>Succeeded"]:::pipe
        C --> X --> F --> Q
    end
    START --> HAND
```

**Advanced aspects:**

- **The way from Git to the cluster:** if the credential for your repository has expired, for example, new commits no longer reach the cluster. The ready-made alert stays silent then, so the example brings [one for this case](../operations/day2-and-production.md#who-notices-that-something-is-wrong). To replace the credential, put the new one into the same secret in AWS Secrets Manager (step 2 of [`README-example.md`](../../README-example.md#before-the-first-real-run) has the command), and run bootstrap again for each cluster that uses it: start a pipeline, and release its plan even if it shows no changes, because bootstrap runs after each apply. Bootstrap stores it in the cluster, asks Argo CD to look at Git again, and waits for the answer. So a wrong password turns this job red. Test the way once on your forge. Change an object in the cluster by hand, and Argo CD must take the change back. Merge a changed manifest, and it must reach the cluster without the pipeline.
- **A merge is the approval.** Nobody releases a manifest a second time. If one commit changes the cluster's Terraform values and its manifests, Argo CD applies the manifests within a few minutes after the merge, even if the plan gate then refuses the Terraform change. So review manifests before the merge, and put the two kinds of change into separate merge requests. For production, let a second person merge, after comparing the content before and after the change ([how](../operations/test-to-production.md#the-content-of-the-cluster)), because the quality gate reads a manifest only as YAML. After such a merge, no job looks into the cluster, so a failed sync can stay unnoticed until Argo CD's own alert reaches a person ([alerts](../operations/day2-and-production.md#who-notices-that-something-is-wrong)).
- **An image must fit the workers' processor.** On a Mac with an Apple processor, a tool can show you the digest of the ARM image alone. On AMD64 workers, the pod then does not run, for example with `CrashLoopBackOff`, and no event names the processor. So write the digest of the image's index, and look whether the index names the workers' processor. `docker buildx imagetools inspect <image>:<tag>` shows both.
- **"Synced" is not enough.** An `Application` can say "Synced" although its last operation failed. Verify therefore stops unless the sync status, the health and the result of the last operation are good. Compare the revision that it prints with the newest commit. If the root `Application` does not become healthy, bootstrap names the pods that are not ready in the namespaces of all Applications, and each namespace that it may not read. `oc logs` or `oc describe pod` says why.
- **After a revert, run bootstrap again,** with a pipeline whose plan you release even if it shows no changes. If Argo CD could not apply a commit and you take it back, the cluster soon matches Git again. Argo CD then has nothing to do, so the failed operation stays its last one, and verify stays red. Bootstrap starts the one sync that is missing. It names the commit that the cluster matches already, so it has nothing to change. Only jobs in the cluster that you have tied to a sync as [hooks](https://argo-cd.readthedocs.io/en/stable/user-guide/sync-waves/) run once more. Bootstrap's log says that it has started this sync, and the `Application` names bootstrap too, in `status.operationState.operation.initiatedBy`. If this sync fails too, bootstrap starts no other one of this commit, and the line `Last answer:` near the end of its log gives Argo CD's reason. Argo CD first tries the refused commit again for about five minutes, and bootstrap waits for that.
- **A team's `Application` can go on showing "Failed",** beside "Synced" and "Healthy", although the cluster matches Git, because bootstrap repairs this only for the root `Application`. If it says `Synced`, one sync by hand clears this and runs the hooks once more. If it says `OutOfSync`, look at the difference first, because the sync also takes back what somebody has changed by hand: `oc patch application "<name>" -n openshift-gitops --type merge -p '{"operation":{"sync":{}}}'`.
- **Removing something:** take it out of Git with a commit, and prune deletes it in the cluster. If you delete the `Application` without cascade instead, everything that it created stays, and Argo CD no longer manages it.
- **Secrets:** put none into Git in clear text, because everybody who can read the repository can read it, also in old commits. Keep them in a store such as AWS Secrets Manager.
- **Its size:** the default workloads of OpenShift GitOps request about 1.6 CPU cores and 2.25 GiB of memory. Your applications have that much less room, so count it in when you plan the workers.
- **What Red Hat installs stays as it is.** Do not remove or replace parts such as monitoring or ingress through Git. The cluster then gets [only limited support, without the SLA](https://github.com/openshift/openshift-docs/blob/main/modules/rosa-sdpolicy-am-limited-support.adoc).
- **One owner for each object:** if a pipeline job changes an object that Argo CD manages, self-heal takes the change back, and the next run makes it again. Decide which of the two may write it.

### An urgent change by hand

If you can, make an urgent change with a merge request too: somebody reviews it, and it stays after the incident. If this takes too long, switch off Argo CD's automatic sync first, because Argo CD otherwise takes your change back. The commands below are for the example's root Application, `cluster-config`. If another Application installs the object, use its name. Do not run bootstrap in the meantime, because it switches the sync on again.

1. Switch the automatic sync off, and wait until no sync is running:

   ```bash
   # Purpose: pause Argo CD for one Application. A sync that already runs is not stopped.
   # Common failure: the wrong cluster. The first command shows which one you are signed in to.
   oc config current-context
   oc -n openshift-gitops patch application cluster-config --type=merge \
     -p '{"spec":{"syncPolicy":{"automated":{"enabled":false}}}}'
   oc -n openshift-gitops get application cluster-config \
     -o jsonpath='{.spec.syncPolicy.automated.enabled}{" "}{.operation}{" "}{.status.operationState.phase}{"\n"}'
   ```

   Go on when the last line shows `false` and the result of the last sync, such as `Succeeded`. If something stands between the two, or if the result is `Running` or `Terminating`, wait. Then change the object, for example with `oc edit`.

2. Bring the same change into Git with a merge request. After the merge, let Argo CD read Git again:

   ```bash
   # Purpose: show which commit Argo CD has read. Go on when it is the commit of your merge.
   # Common failure: switching the sync on before that. Argo CD then restores the older version from Git.
   oc -n openshift-gitops annotate application cluster-config argocd.argoproj.io/refresh=hard --overwrite
   oc -n openshift-gitops get application cluster-config \
     -o jsonpath='{.status.sync.revision}{" "}{.status.sync.status}{"\n"}'
   ```

3. Switch the automatic sync on again. The Application must show the commit of your merge, `Synced` and `Healthy`, and your change must still be in the cluster:

   ```bash
   # Purpose: Argo CD takes over again. Common failure: forgetting this step. Changes in Git then no longer arrive.
   oc -n openshift-gitops patch application cluster-config --type=merge \
     -p '{"spec":{"syncPolicy":{"automated":{"enabled":true}}}}'
   oc -n openshift-gitops get application cluster-config \
     -o jsonpath='{.status.sync.revision}{" "}{.status.sync.status}{" "}{.status.health.status}{"\n"}'
   ```

The switch keeps the settings `prune` and `selfHeal` ([Argo CD: automated sync](https://argo-cd.readthedocs.io/en/stable/user-guide/auto_sync/)).

### Move the content to a repository of its own

Every merge to `main` makes a waiting plan useless, and whoever can merge there can also start lifecycle runs. With the folder `clusters/<name>/gitops` in a second repository, applications change without touching either, and a merge there reaches the cluster without a pipeline. The change is small:

1. Put the content into the second repository, under the same path, and protect its `main`.
2. Store the read-only credential of the second repository, with its `url`, under the name that bootstrap reads (`README-example.md`, step 2). All clusters of the pipeline share this one credential, so move their folders together. A cluster that still reads the first repository goes on with the access that it has. Its next bootstrap would stop, because the credential no longer fits its address, so run none for it until its folder has moved too.
3. In the first repository, name the second one as `repoURL` in `root-application.yaml` with a merge, and let the pipeline run up to bootstrap, which hands the new address and the credential to the cluster.
4. When each cluster is `Synced` and `Healthy` at a commit of the new repository, delete the old folders from the first one, with a second merge. If you delete it in step 3 already, Argo CD finds no content until bootstrap has run: it says `Unknown`, with `app path does not exist`. It removes nothing in the cluster, but it also delivers nothing.

From then on, compare the revision that verify prints with the newest commit of the second repository, or with the tag or commit that you have pinned. The quality gate of the first one no longer reads this content, so give the second one its own check, at least for secrets and for YAML that cannot be read.

### Decide what Argo CD may do

The default instance of OpenShift GitOps is meant for cluster configuration and may manage only [a limited set of resources](https://docs.redhat.com/en/documentation/red_hat_openshift_gitops/1.22/deploy-gitops_inbuilt_permissions_for_cluster_config) until you allow more. So a manifest of another kind can fail although it is correct. Start with something small, such as the console banner in this example. When you need more, bind a ClusterRole of your own to Argo CD's service account. Do not edit the default role, because the Operator writes it back. Everyone who can merge into Argo CD's folder uses these rights too, so grant only what the folder needs. For application teams you can choose:

- **An instance for each team** keeps its rights apart, and you run more instances. Choose it when teams must not reach each other's namespaces.
- **An `AppProject` for each team** in one shared instance is less work, but a mistake in its rules can open too much. Choose it for a few teams that trust each other.

### Give an application its own AWS role

An application that uses AWS can have a role of its own through its service account, so it needs no stored key. The role's trust policy names this service account, and as the audience the word `openshift`, because ROSA HCP puts this word into the token of a pod:

```hcl
# <issuer> is the address of the cluster's OIDC provider without https://.
Condition = {
  StringEquals = {
    "<issuer>:sub" = "system:serviceaccount:<namespace>:<service-account>"
    "<issuer>:aud" = "openshift"
  }
}
```

Guides for EKS name `sts.amazonaws.com` here. With this word AWS refuses the role, and Argo CD shows only "Degraded". The reason, `AccessDenied`, stands in the application's own log. If the role must keep that word, because a cluster on EKS uses it too, give the service account the annotation `eks.amazonaws.com/audience: sts.amazonaws.com`. After a rebuild, the role also needs [the new issuer](../operations/day2-and-production.md#backup-and-rebuild).

## Tekton: pipelines inside the cluster

With [Tekton](https://tekton.dev/docs/), your application teams need no runner outside the cluster, because it runs the steps of a pipeline as pods on the worker nodes. Red Hat ships it as [OpenShift Pipelines](https://docs.redhat.com/en/documentation/red_hat_openshift_pipelines/1.24).

**Use it for application builds** that must stay in the cluster's network, that should follow the cluster's RBAC and quotas, that need signed provenance (Tekton Chains), or whose pipeline lies in the application's repository ([Pipelines as Code](https://docs.redhat.com/en/documentation/red_hat_openshift_pipelines/1.24/integrate-con_about_pipelines_as_code)).

**Leave the life of the cluster on which it runs to the forge's pipeline:**

- Tekton cannot create this cluster and cannot reliably repair or delete it. For that, it needs another cluster that always runs.
- Its approval step is a Technology Preview in version 1.24. Red Hat does not recommend that for production.
- For AWS, the documentation of version 1.24 shows only stored keys in a service account's secret, no sign-in with an ID token. If you use a newer version, look up this point and the approval step again.

## Which combination fits

Two questions are enough to choose: who has to notice a change that somebody makes by hand, and where may the builds of the applications run?

| Combination | What it gives you | What it costs you | Choose it when |
|---|---|---|---|
| **The forge's pipeline alone,** with `oc` or `helm` | One tool and one log for the cluster and its content. Nothing more runs in the cluster | Nobody notices drift between two runs. Each delivery needs a runner that reaches the cluster's API, and a sign-in with strong rights | you have one cluster that changes rarely, and few people may change it |
| **The forge's pipeline and Argo CD** | Argo CD corrects drift by itself. After bootstrap, a merge reaches the cluster without a runner | A second tool to upgrade and watch, with its CPU and memory in each cluster. A merge is the only approval for manifests | a platform team manages several clusters, or must show that they match Git. This example uses this one |
| **Tekton for builds and Argo CD for delivery** | Builds stay in the cluster's network, under its RBAC and quotas, and can have signed provenance | One more Operator to run, and the builds take room on your worker nodes. The cluster itself still needs the forge's pipeline | application teams build on a platform that exists already. It works beside the platform team's pipeline and Argo CD |

You can add Argo CD later, but somebody must then first write into Git what was changed by hand. If a second cluster is in sight, begin with Argo CD.

## See the first sync of Argo CD

When Argo CD has taken the cluster's content from Git for the first time, each later merge reaches the cluster without a pipeline. Follow [`first-setup.md`](../setup/first-setup.md) to the apply and the bootstrap of your first cluster. For a private repository, store Argo CD's credential before the apply, because bootstrap brings it into the cluster. Then ask the cluster:

```bash
# Purpose: show whether the cluster has taken its content from Git, and from which commit.
# Common failure: "Unknown" in place of "Synced". Argo CD cannot read the repository; look at its address and credential.
oc get applications.argoproj.io cluster-config -n openshift-gitops \
  -o jsonpath='{.status.sync.status}{" "}{.status.health.status}{" "}{.status.sync.revision}{"\n"}'
```

The good answer is `Synced Healthy` and the commit that you have merged. Tekton does not need Argo CD, but it is easier to add when this works.

## Try the quality gate on Tekton

If your teams already use OpenShift Pipelines, the quality gate, which checks each change before the merge, can run there too. OpenShift Pipelines brings *Pipelines as Code*, a service that hears of each merge request and starts the gate as a pod. A red gate holds the merge back. On a small cluster with two workers, a merge request has its result after about three minutes. These steps are for GitLab:

1. **Install the Operator *Red Hat OpenShift Pipelines*,** and allow about seven minutes for it. It is ready when `oc get route pipelines-as-code-controller -n openshift-pipelines` shows an address. The webhook of step 5 goes there.
2. **Copy `tekton/check.yaml` to `.tekton/check.yaml`,** put your job image into it, and merge this to `main`. Only from then on does a merge request start the gate, because step 4 takes the file from there. The image needs Python 3.10 or newer for the scanners, and jq 1.7 or newer. If it sets a variable that names a sign-in, empty this variable as the file does for `KUBECONFIG`. Otherwise `scripts/no-credentials.sh` stops the gate.
3. **Make an access token of the project** with the role Developer and the scope `api`. With it, Pipelines as Code reads the repository and reports the result.
4. **Tell Pipelines as Code about the repository.** Make a namespace with a secret named `gitlab`, which holds the token under `token` and a long random word under `hook`. Then apply this file:

   ```yaml
   # Purpose: connects one GitLab project with the namespace in which its gate runs.
   # Common failure: no pull secret for the job image. Give one to the service account that runs the pods.
   apiVersion: pipelinesascode.tekton.dev/v1alpha1
   kind: Repository
   metadata:
     name: clusters
     namespace: quality-gate
   spec:
     url: https://gitlab.example.com/platform/clusters
     git_provider:
       type: gitlab
       url: https://gitlab.example.com
       secret: {name: gitlab, key: token}
       webhook_secret: {name: gitlab, key: hook}
     settings:
       # The gate's file comes from main, so that no merge request can bring a gate of its own.
       pipelinerun_provenance: default_branch
   ```

5. **Add a webhook to the project in GitLab.** Its address is the route of `pipelines-as-code-controller` in the namespace `openshift-pipelines`, and its secret is the word from `hook`. Choose merge request events, comments and push events. Your GitLab must reach this route on port 443. If the cluster's ingress is private, that needs a way from GitLab into the cluster's network.
6. **Switch on "Pipelines must succeed"** in the project's merge request settings, and leave "Skipped pipelines are considered successful" off. GitLab then treats the result from Tekton like that of a pipeline of its own.

**Advanced aspects:**

- **GitLab's own job `check` goes on beside it** and needs its runner. The merge request then shows two results, `check` and `Pipelines as Code CI / check`, and with "Pipelines must succeed" GitLab waits for both. Keep both until the Tekton check has proven itself. To let Tekton alone gate merge requests, set the existing `merge_request_event` rule under `workflow: rules:` in `.gitlab-ci.yml` to `when: never`. Keep the `check` definition: `make check` tests that it exists. Push and scheduled checks still use the GitLab runner, so keep that runner if you use either. Then open a good and a bad merge request, and a third one while the webhook is switched off. Only the good one may be mergeable: GitLab must also hold back a merge request for which no result arrives at all.
- **The file from `main` is only half of the protection.** With `default_branch`, a merge request cannot replace `.tekton/check.yaml`. But the `Makefile` and the scripts that the gate calls still come from the merge request. So keep reading each change to them before you merge, as in GitLab's own form.
- **The log stays in the cluster.** The merge request shows only green or red, and a link to the cluster's console. Whoever has to repair a change needs a sign-in there, or does not learn the reason.
- **A GitLab with a certificate of your own CA:** the controller of Pipelines as Code and the clone task must both trust it. For the controller, look for the way in the guide of your version, and open one test merge request before you rely on the gate. For the clone, give the task `git-clone` the workspace `ssl-ca-directory` with a ConfigMap that holds the CA under `ca-bundle.crt`.
- **Room on the worker nodes:** each run loads its tools and providers anew, about 4 GB, and holds them on the node's disk until its pod is deleted. Limit the runs that are kept with the annotation `pipelinesascode.tekton.dev/max-keep-runs`.
