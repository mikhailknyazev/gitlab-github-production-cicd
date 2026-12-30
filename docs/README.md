# The guides of this example

These guides lead you from a first look at the design to the daily work with clusters. They stand in four folders, by what you
want to do. Each guide stands alone, so read only the ones that you need. If you are new here,
[Where to start](../README.md#where-to-start) on the front page leads you to the right one.

The last column names the part of the article [*Using GitLab or GitHub for Production CI/CD with AWS and OpenShift*](https://www.linkedin.com/pulse/using-gitlab-github-production-cicd-aws-openshift-knyazev-phd-sndkc) that gives the
reasons.

## `design/`: understand the design, and decide

| Guide | What it holds | Use it to | Article |
|---|---|---|---|
| [`architecture.md`](design/architecture.md) | The whole design on one page, in diagrams | explain the design to your team or to a security reviewer | All parts |
| [`use-cases.md`](design/use-cases.md) | Common needs, such as an audit or short-lived clusters, each with the files that answer it | find where your need is met, and what your team has to add | All parts |
| [`decisions.md`](design/decisions.md) | The main decisions, each with its alternative and trade-off | adapt the design to your company | All parts |
| [`demonstrated.md`](design/demonstrated.md) | What the example has done on real clusters, and how long each step takes | choose what to try first in your own environment | All parts |
| [`argo-cd-and-tekton.md`](design/argo-cd-and-tekton.md) | The forge's pipeline, Argo CD and Tekton: which tool does what | decide where a change belongs, and make an urgent one by hand | Part 1 |
| [`other-forges.md`](design/other-forges.md) | GitLab.com, paid subscriptions, and what another forge must be able to do | choose a forge or a subscription | Part 8 |

## `setup/`: prepare everything before the first cluster

| Guide | What it holds | Use it to | Article |
|---|---|---|---|
| [`your-own-pipelines.md`](setup/your-own-pipelines.md) | The steps from this example to pipelines of your own | plan the whole way, also if a pipeline already manages your cluster | Conclusion |
| [`network-prerequisites.md`](setup/network-prerequisites.md) | The subnets, address ranges and ways out that a cluster needs | give your network team a checklist | Parts 6 and 7 |
| [`first-setup.md`](setup/first-setup.md) | GitLab, step by step: from an empty project to the first plan, and the way to remove the setup again | set up the pipeline on GitLab | Part 7 |
| [`forge-settings.md`](setup/forge-settings.md) | Every GitLab setting for the project and the runners that does not stand in a pipeline file | set the project's protections, and check them later | Part 7 |
| [`running-gitlab-ce.md`](setup/running-gitlab-ce.md) | A GitLab server of your own on AWS: how to protect, upgrade, back up and move it | run GitLab Community Edition yourself | Part 7 |
| [`github-form.md`](setup/github-form.md) | GitHub: what is different there, and the setup in order | set up the pipeline on GitHub | Part 8 |
| [`sign-in-without-a-password.md`](setup/sign-in-without-a-password.md) | Sign-in to the cluster with short-lived identities, for the pipeline and for people, and the way in for an emergency | prepare a cluster that stays for long | Parts 4 and 6 |
| [`several-accounts.md`](setup/several-accounts.md) | One shared project for the code, and one project for each AWS account | add an AWS account, or a fifth cluster | Parts 1, 4 and 7 |

## `operations/`: work with clusters

| Guide | What it holds | Use it to | Article |
|---|---|---|---|
| [`plan-and-apply.md`](operations/plan-and-apply.md) | What to look for in a plan, and what to do when a job refuses it or ends red | release a change | Parts 2 and 5 |
| [`test-to-production.md`](operations/test-to-production.md) | What differs between test and production, and how a change moves from one to the other | choose your environments, and bring a change to production | Parts 1 and 2 |
| [`day2-and-production.md`](operations/day2-and-production.md) | Size, upgrades, a newer version of this example, product teams, rebuild, alerts and the audit log | change, hand over or recover a cluster that runs | Parts 2, 5, 6 and 7 |
| [`removing-a-cluster.md`](operations/removing-a-cluster.md) | What the destroy job checks, what can stay in AWS, and timers | remove a cluster, and stop its costs | Part 2 |

## `reference/`: look something up

| Guide | What it holds | Use it to | Article |
|---|---|---|---|
| [`quality-gate.md`](reference/quality-gate.md) | Every check of the quality gate, the findings that the example accepts, and further checks | understand a red check, or add one of your own | Part 3 |
| [`roles-in-detail.md`](reference/roles-in-detail.md) | What each of the pipeline's three AWS roles may do, condition by condition | answer your security team, or give a job one more right | Part 4 |
| [`listings.md`](reference/listings.md) | The shared GitLab lifecycle job, the cluster sign-in and the repository credential, in full | read them before you change the pipeline files | Parts 2 and 6 |

The commands for each step stand in [`README-example.md`](../README-example.md). The folders
[`scripts/`](../scripts/README.md), [`terraform/`](../terraform/README.md) and
[`tests/`](../tests/README.md) explain their own files.
