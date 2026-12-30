# The main decisions and their alternatives

This page helps you to adapt the design to your company. For each main decision, it gives the reason, the price, and the alternative with the case that it fits. The part in brackets is the one in the article.

1. **One pipeline checks code (the quality gate), another changes clusters (the lifecycle pipeline)** (Part 1):
   - Why: code that nobody has reviewed must not reach a cloud sign-in.
   - Price: with this split, you see the real plan only after the merge. A wrong plan is not released, and a new merge request repairs it.
   - Alternative: `terraform plan` on every merge request. Everybody sees the real changes before the merge, but a job that the author can change then needs access to AWS and to the state.
   - It fits when: only people who may read the clusters' passwords can open a merge request.
2. **The logic is in shell scripts, not in the pipeline's YAML** (Part 1):
   - Why: GitLab, GitHub and a terminal run the same checks and commands. An engineer can still remove a cluster while the forge (GitLab or GitHub) is down.
   - Price: you maintain shell scripts, and the quality gate must check and test them.
   - Alternative: what the forge offers, such as ready-made GitHub Actions for Terraform. You write less yourself. But if the safety checks are only there, you have none when you work from a terminal.
   - It fits when: you are sure to stay on one forge, and a removal can wait until the forge works again.
3. **One Terraform configuration for all clusters** (Part 1):
   - Why: you repair something once, not once for each cluster.
   - Price: a fault in the shared code reaches each cluster with its next plan. So try a change on a test cluster first. With a project for each environment, production takes the new version of the shared code only when you decide ([how](../operations/test-to-production.md)).
   - Alternative: a copy for each cluster. A change then touches only one cluster, but with time the copies differ, and each fix must be made in every copy.
   - It fits when: the clusters have little in common, or different teams own them.
4. **Terraform code that calls Red Hat's provider directly, without a ready-made module or pattern** (Part 1):
   - Why: your code shows every argument, and you can use a new argument as soon as the provider has it.
   - Price: you look after the required fields yourself, such as the billing account and the tags of the operator roles.
   - Alternative 1: [Red Hat's Terraform module](https://github.com/terraform-redhat/terraform-rhcs-rosa-hcp). It creates a cluster with its network and roles from a few inputs, and Red Hat keeps it up to date. A new argument must first appear in the module.
   - It fits when: you want standard clusters, and the module has every setting that you need.
   - Alternative 2: [the ROSA validated pattern](https://github.com/rh-mobb/validated-pattern-terraform-rosa) of Red Hat's Managed OpenShift Black Belt team. It is a whole platform in three repositories: Terraform, Helm charts and a cluster configuration for Argo CD. Your team takes over and maintains much more code.
   - It fits when: you need many of its functions, such as encryption keys, shared storage or a cluster without a way out to the internet.
   - With both alternatives, the steps of the pipeline stay the same. The roles in `terraform/pipeline-trust/` and the rules in `scripts/plan-gate.jq` must then allow the resources that the larger code creates.
5. **Separate AWS IAM roles for plan, deploy and access, which the pipeline does not manage** (Part 4):
   - Why: each step gets only the rights that it needs, and no job can change its own role.
   - Price: an administrator creates the roles, and applies them again for each new cluster.
   - Alternative: one broad role for all jobs. It is quicker to set up, but every job can then delete every cluster. Access keys that the forge stores are no good alternative, because they can leak and stay valid until somebody replaces them.
   - It fits when: the account is a test account in which nothing is worth protecting.
6. **Apply runs a saved plan, which a person names by its SHA-256 checksum** (Parts 2 and 5):
   - Why: apply runs exactly the saved plan that a person has read.
   - Price: after each merge to `main`, the waiting plans are refused, and you make new ones.
   - Alternatives: let apply make a new plan, which nobody has read. Or pass the saved plan on as a job artifact, which is simpler, but more people can then read it, and it contains secrets in clear text.
   - It fits when: a wrong change is harmless (new plan), or everybody who can download the artifact may read the secrets in it.
7. **Argo CD for what is in the cluster** (Parts 1 and 6):
   - Why: it goes on working when the pipeline has ended. With automatic sync and `selfHeal: true`, as in this example, it also takes back changes made by hand.
   - Price: you run a second tool, and each object must belong either to a pipeline job or to Argo CD.
   - Alternative 1: `oc apply` from the pipeline. There is no second tool, but nothing notices a manual change between two runs.
   - It fits when: you have one or two clusters that rarely change.
   - Alternative 2: OpenShift Pipelines (Tekton) for everything. It runs inside a cluster and is good at building applications. For the life of a cluster, it needs another cluster that is always up.
   - It fits when: you already run such a cluster. [`argo-cd-and-tekton.md`](argo-cd-and-tekton.md) compares the combinations.
8. **Only bootstrap and verify run inside a private cluster's network** (Part 6):
   - Why: the jobs on the cluster-access runner cannot create or delete a cluster.
   - Price: you provide a separate cluster-access runner. If it stands outside `machine_cidr`, you attach one more security group after each create.
   - Alternative: all jobs on one runner inside. There is one machine to look after, but whoever takes it over can delete clusters and reach the private network.
   - It fits when: the network holds nothing except these clusters.
9. **The lock on Terraform's state is a file in S3** (Part 5):
   - Why: there is no separate service for locks to look after.
   - Price: a job that is killed can leave a lock behind. An engineer must remove it from a terminal, and first make sure that the job has really ended.
   - Alternative: a lock table in DynamoDB, which HashiCorp marks as [deprecated](https://developer.hashicorp.com/terraform/language/backend/s3#state-locking). A killed job can leave a lock there too.
   - It fits when: you must keep a Terraform version from before S3 locks.
10. **The free editions are the starting point** (Part 8):
    - Why: GitLab Community Edition has every control that the design needs. On GitHub Free, rules in AWS, guards in the scripts and rules of the team cover the gaps.
    - Price: on a private repository, neither free edition forces a named second person to approve. And also with a free edition, you pay for the runners, the network and the cluster.
    - Alternative: a paid subscription. The forge itself then enforces more, for a price per user and month.
    - It fits when: an auditor or your own policy asks that the product, and not the team, enforces the second person.
11. **ID tokens instead of an administrator's password, for clusters that live long** (Parts 4 and 6). This is one optional setting on both forges, and you choose it before the create.
    - Why: the password lies in Terraform's state and in Secrets Manager, and everybody who can read one of them is an administrator of the cluster.
    - Price: the cluster trusts one OIDC issuer only, so people must sign in through the same one. That works with a GitLab of your own, not with GitHub.com or GitLab.com. If people need the web console, it takes an OAuth application of its own, and you must prepare the emergency access before the forge is down for the first time.
    - Alternative: keep the administrator with the password, which is the default. It is simpler, and you can add your company's identity provider for people, if ROSA supports its kind.
    - It fits when: the cluster is for tests and lives a short time, or your people must sign in through your company's identity provider.
12. **An existing cluster is replaced, not taken over** (Part 1):
    - Why: `terraform import` does not bring back every setting of a ROSA HCP cluster, such as the administrator's password. After an import, the provider and the plan gate refuse later changes.
    - Price: you create a new cluster beside the old one, restore the data of the applications, and pay for both clusters until the traffic has moved.
    - Alternative: leave the cluster with the tool that created it, and let only Argo CD manage its content.
    - It fits when: the cluster will be removed soon anyway.
