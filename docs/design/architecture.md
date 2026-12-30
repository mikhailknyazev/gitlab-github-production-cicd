# The whole design on one page

This page shows the whole design in diagrams, so that you can explain it to your team or your security reviewers in a few minutes. There are two paths: the checks before a merge, and the jobs that change a cluster after it. In all pictures of this repository, orange is a person, blue the pipeline, dark gray GitLab or GitHub, green AWS and Red Hat, and purple the cluster with Argo CD.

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
  "flowchart": {"wrappingWidth": 300}
}}%%
flowchart TB
    classDef person fill:#b45309,stroke:#92400e,color:#fff,rx:8,ry:8
    classDef pipe fill:#1e40af,stroke:#1e3a8a,color:#fff,rx:8,ry:8
    classDef forge fill:#475569,stroke:#334155,color:#fff,rx:8,ry:8
    classDef cloud fill:#047857,stroke:#065f46,color:#fff,rx:8,ry:8
    classDef inside fill:#7c3aed,stroke:#5b21b6,color:#fff,rx:8,ry:8
    subgraph CODE ["Checking code"]
        direction LR
        CHANGE["A person opens<br/>a merge request"]:::person
        GATE["Quality gate<br/>ten offline checks,<br/>no credential"]:::pipe
        MAIN["Merge into<br/>main"]:::forge
        CHANGE --> GATE --> MAIN
    end
    subgraph RUN ["Changing one named cluster: a person starts the run and releases apply"]
        direction LR
        OUTSIDE["Runner lifecycle,<br/>outside the network<br/>plan: plan role<br/>apply, destroy: deploy role"]:::pipe
        INSIDE["Runner cluster-access,<br/>inside if the API is private<br/>bootstrap, verify:<br/>access role"]:::pipe
        OUTSIDE -- "after<br/>apply" --> INSIDE
    end
    subgraph TARGET ["What changes"]
        direction LR
        SERVICES["AWS and Red Hat<br/>roles, secrets, state,<br/>saved plans"]:::cloud
        CLUSTER["The ROSA HCP cluster<br/>Argo CD follows Git"]:::inside
        SERVICES -- "create, change,<br/>remove" --> CLUSTER
    end
    CODE --> RUN --> TARGET
```

## The parts and their network connections

Your network team can allow exactly the outbound connections that the design needs, and no others. This picture shows which part opens each of them:

```mermaid
%%{init: {
  "theme": "base",
  "themeVariables": {
    "primaryColor": "#1e40af", "primaryTextColor": "#1e293b", "primaryBorderColor": "#1e3a8a",
    "secondaryColor": "#047857", "secondaryTextColor": "#1e293b", "tertiaryColor": "#7c3aed",
    "tertiaryTextColor": "#1e293b", "lineColor": "#475569", "textColor": "#1e293b",
    "mainBkg": "#f8fafc", "nodeBorder": "#64748b", "titleColor": "#1e293b",
    "clusterBkg": "#f1f5f9", "clusterBorder": "#94a3b8",
    "edgeLabelBackground": "#f1f5f9", "fontSize": "13px",
    "actorBkg": "#f1f5f9", "actorTextColor": "#1e293b", "actorBorder": "#64748b",
    "actorLineColor": "#94a3b8", "signalColor": "#475569", "signalTextColor": "#1e293b",
    "labelBoxBkgColor": "#f1f5f9", "labelBoxBorderColor": "#94a3b8", "labelTextColor": "#1e293b",
    "loopTextColor": "#1e293b", "noteBkgColor": "#f1f5f9", "noteTextColor": "#1e293b",
    "noteBorderColor": "#94a3b8", "sequenceNumberColor": "#ffffff"
  },
  "flowchart": {"nodeSpacing": 40, "rankSpacing": 50, "wrappingWidth": 300}
}}%%
flowchart TB
    classDef person fill:#b45309,stroke:#92400e,color:#fff,rx:8,ry:8
    classDef pipe fill:#1e40af,stroke:#1e3a8a,color:#fff,rx:8,ry:8
    classDef forge fill:#475569,stroke:#334155,color:#fff,rx:8,ry:8
    classDef cloud fill:#047857,stroke:#065f46,color:#fff,rx:8,ry:8
    classDef inside fill:#7c3aed,stroke:#5b21b6,color:#fff,rx:8,ry:8
    P["A person"]:::person
    subgraph RUNNERS ["Both runners"]
        direction LR
        OUT["lifecycle: plan,<br/>apply, destroy"]:::pipe
        IN["cluster-access:<br/>bootstrap, verify"]:::pipe
    end
    W["Worker nodes<br/>with Argo CD"]:::inside
    subgraph ALL ["Services outside the cluster's network"]
        subgraph TO [" "]
            G["GitLab or GitHub:<br/>jobs, code, images"]:::forge
            ACC["AWS: roles, state,<br/>saved plans, secrets"]:::cloud
        end
        RH["Red Hat's service"]:::cloud
    end
    EP["PrivateLink endpoint<br/>of the cluster API"]:::cloud
    P -->|"1"| G
    RUNNERS -->|"2 and 3"| TO
    OUT -->|"4"| RH
    IN -->|"5"| EP
    W -->|"6"| ALL
```

*An arrow points to the side that is called. The forge never calls a runner, and nothing outside calls into a private cluster's network.*

The table has the numbers of the picture. All connections use port 443, except row 6 when Argo CD reads Git with a deploy key: that is SSH on port 22.

| No. | From | To | Why |
|---|---|---|---|
| 1 | a person | the forge | start a run, review the plan, release apply |
| 2 | both runners | the forge | fetch jobs, code and job images; report results |
| 3 | both runners | AWS | exchange ID tokens for roles; read/write state, plans and secrets |
| 4 | lifecycle runner | Red Hat | create, update and delete the cluster |
| 5 | cluster-access runner | PrivateLink endpoint | bootstrap and verify call the cluster API |
| 6 | worker nodes | the forge, Red Hat, AWS | Argo CD reads Git; cluster pulls images and updates |

If the cluster's API is public, the cluster-access runner can stand outside the cluster's network, and connection 5 goes over the internet. On GitLab, keep this runner apart from the `lifecycle` runner, because jobs on that one can use the deploy role. Both runners also download command-line tools and Terraform providers ([`network-prerequisites.md`](../setup/network-prerequisites.md)).

## The Terraform folders

No pipeline job can widen its own rights, because the pipeline applies only one of the five folders, `terraform/cluster/`. An administrator applies the others from a terminal; `terraform/github-runner/` is needed only for a private cluster on GitHub.

| Folder | What it creates | Why it is separate | What it needs first |
|---|---|---|---|
| `terraform/state-bucket/` | State bucket (S3, for state and saved plans) | It must exist before the first cluster has a state | AWS Region and a free bucket name |
| `terraform/pipeline-trust/` | Three AWS IAM roles and, if the account has none yet, the forge's OIDC identity provider | The pipeline cannot change its own rights | State bucket, prefix of Red Hat's account roles, names of the secrets, and the forge's repository |
| `terraform/github-runner/` | CodeBuild project that starts a runner for each GitHub job that needs a private cluster API | No commit can change the rules that decide which job gets a runner | State bucket, cluster network, the GitHub account IDs of the people who may deploy, and a token of a repository administrator, which CodeBuild keeps |
| `terraform/cost-guard/` | CloudWatch billing alarm | It belongs in the account that pays; billing metrics exist only in `us-east-1` | Sign-in to the paying account |
| `terraform/cluster/` | Cluster, operator roles, OIDC configuration, worker pools and the administrator's secret | All clusters share it; each has its own folder in `clusters/` | State bucket, IAM roles, both Red Hat service accounts and the network |

## Jobs and roles

Each job of the lifecycle pipeline signs in to AWS with one of three roles: plan, deploy or access. If somebody takes over a job, they get only this role's rights in AWS, and only until its AWS session ends, after three hours at the latest:

| Job | Role | AWS session | Job limit | Started by |
|---|---|---|---|---|
| plan | plan | 1 hour | 15 minutes | a person, when starting the run |
| apply | deploy | 3 hours | 160 minutes | a person, with the plan checksum |
| bootstrap | access | 2 hours | 100 minutes | automatically after apply |
| verify | access | 1 hour | 45 minutes | automatically after bootstrap |
| destroy | deploy | 3 hours | 170 minutes | a person, with a typed confirmation |

On GitHub, plan, apply and destroy are workflows of their own that a person starts. Bootstrap and verify follow apply in the same run.

- **The plan role** changes no cluster. It writes lock files and saved plans, and it reads Terraform's state. By default, the cluster administrator's password is in it.
- **The deploy role** has the most power. It creates, changes and deletes the clusters on its list in AWS, and decides whom their operator roles trust. At Red Hat, the service account limits what it can do.
- **The access role** changes nothing in AWS. But it reads the administrator's sign-in of each cluster on its list, so whoever holds this role controls these clusters.

## What protects a cluster

If security asks what stops a stolen key, a wrong plan or two runs at once, answer with these five measures:

1. **No stored key for AWS.** Each job exchanges a token that the forge has signed for a short AWS session. The two Red Hat service accounts stay in AWS Secrets Manager.
2. **The plan gate and a person look at each plan.** The plan gate, `scripts/plan-gate.jq`, refuses what could do the most harm, for example a plan that deletes or replaces a cluster, or one that goes beyond your size limits ([all its rules](../reference/quality-gate.md#what-each-step-checks)). Then a person [reads the plan](../operations/plan-and-apply.md#read-the-plan) and gives its checksum. Apply runs exactly this file or stops.
3. **One change at a time for each cluster.** On GitLab, all lifecycle jobs of a cluster wait for each other. On GitHub, apply and destroy wait for each other, and a plan may run beside them. While Terraform works, its lock file in S3 also stops a run from a terminal. And if the state has changed since the plan, Terraform refuses the plan.
4. **The jobs inside the network cannot create or delete a cluster.** Only bootstrap and verify run there, and their jobs get the access role, never the deploy role. With the access role, they sign in to the clusters as administrator, so protect this runner like an administrator's machine.
5. **A check for leftovers after the destroy.** The job makes sure that Terraform's state is empty and that AWS lists nothing with the cluster's tags. A person then looks at Red Hat's lists of clusters and OIDC configurations, and for resources that do not have these tags ([what can be left](../operations/removing-a-cluster.md#what-can-be-left-behind)).

## The secrets that remain

The table tells an auditor who can read what, and it names the one secret that you can avoid altogether: the administrator's password.

| Secret | Where it lies | Who can read it | When it changes |
|---|---|---|---|
| Login of the Red Hat service account for plan | AWS Secrets Manager | plan role | rotated by your team |
| Login of the Red Hat service account for apply and destroy | AWS Secrets Manager | deploy role | rotated by your team |
| Argo CD credential for a private repository | AWS Secrets Manager and the cluster | access role, cluster administrators | rotate the secret and re-run bootstrap on each cluster; revoke after removing the last cluster |
| Cluster administrator password | AWS Secrets Manager and Terraform state | all three roles | never, while the cluster exists; [avoid this secret](../setup/sign-in-without-a-password.md) by setting `sign_in` before the create |
| Certificate of the temporary administrator, only with `sign_in` | AWS Secrets Manager | deploy and access roles | expires after four hours |
| Saved plan | State bucket (S3 marks unused plans for deletion after one to two days, and their old versions a day or two later) | deploy role | deleted after apply |

The administrators of your AWS account can also read these secrets, and so can everybody whose rights let them read S3 or Secrets Manager broadly.

## The limits of the design, and what stays your part

Plan for these limits now, because a change of the layout is much more work once clusters are in production:

- **Four clusters for each set of roles** (plan, deploy and access), fewer if their names are long, because IAM limits the size of a role's policies. For the fifth cluster, you need a second set. [`several-accounts.md`](../setup/several-accounts.md) shows how, on GitLab and on GitHub.
- **One AWS account and one state bucket for each GitLab project or GitHub repository.** On GitLab, the reviewed pipeline file names them, on GitHub the repository's variables. [`several-accounts.md`](../setup/several-accounts.md) shows how to use more accounts.
- **Some people can change the rules.** On GitLab, each Maintainer or higher can change the project's settings. On GitHub Free, everybody with write access can change `main` of a private repository. Trust each of them as much as the deploy role.
- **Your part:** the VPC, timers for clusters with an end date, sign-in for users, and backups of application data. See [`network-prerequisites.md`](../setup/network-prerequisites.md), [`removing-a-cluster.md`](../operations/removing-a-cluster.md) and [`day2-and-production.md`](../operations/day2-and-production.md).
