# A cluster without an administrator's password

By default, the example creates an administrator with a password, and this password stands in Terraform's state and in an AWS secret. This page shows the way without it: the pipeline and your people sign in to the cluster with short-lived identities.

**Try this on a test cluster first,** above all the emergency way in. If you need a private API, try `sign_in` together with it. A company identity provider does not work with `sign_in` in this example ([why](#how-people-get-in)). Leave `console_client` in `terraform/cluster/access.tf` as it is, even if nobody uses the web console: without it, OpenShift may refuse the next minor version. [`demonstrated.md`](../design/demonstrated.md#sign-in-without-stored-keys) shows what works already on real clusters.

**Use case.** Your security team wants a list of everybody who may enter a production cluster: a few people by name, and one pipeline. With `sign_in`, there is no password that somebody could copy and pass on. Bootstrap, the job that installs Argo CD, and verify, the job that checks the cluster, show the cluster their own ID token, as they do in AWS.

Decide this before you create the cluster:

1. **Password or `sign_in`:** you choose once, because Red Hat fixes this setting at the create.
   - **The password** needs no preparation, works from a terminal too, and lets you add your company's identity provider for people. But it lies in the state and in AWS as long as the cluster lives. It fits a test cluster that lives a short time.
   - **`sign_in`** leaves no password to steal. In return, jobs and people share one issuer, and you must practice the emergency way in. It fits a cluster that lives long.
2. **How people sign in:** the cluster accepts the tokens of one outside service, the *OIDC issuer*, for jobs and people together. In this example it is GitLab or GitHub. People can sign in through a GitLab of your own, not through GitHub.com or GitLab.com.
3. **Who helps in an emergency:** while GitLab or GitHub is down, the only way in is a temporary administrator from Red Hat, which the `rosa` CLI calls a break-glass credential. Name two engineers who can take one.

## How it works

A ROSA HCP cluster can [trust one external OIDC issuer](https://cloud.redhat.com/experts/rosa/entra-external-auth/) instead of its own OAuth server. Here this issuer is GitLab or GitHub:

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
    subgraph FIRST ["Apply, the first time"]
        direction LR
        A["1 Create the cluster,<br/>and name GitLab or<br/>GitHub as its issuer"]:::pipe
        B["2 Ask Red Hat for<br/>a temporary<br/>administrator"]:::pipe
        C["3 Store its certificate,<br/>valid for four hours,<br/>in Secrets Manager"]:::pipe
        A --> B --> C
    end
    subgraph BOOT ["The first bootstrap"]
        direction LR
        D["4 Show the job's ID token<br/>to the cluster API:<br/>what is my name?"]:::pipe
        E["5 Read the<br/>certificate"]:::pipe
        G["6 Give exactly this name<br/>the administrator's<br/>right"]:::pipe
        D --> E --> G
    end
    subgraph THEN ["From then on"]
        direction LR
        H["7 Bootstrap and verify<br/>sign in with their<br/>own ID token"]:::pipe
    end
    FIRST --> BOOT --> THEN
```

*Steps 2, 3, 5 and 6 belong to the first setup. Once this sign-in works, they come back only in special cases, for example when you change `pipeline` or raise `first_admin`.*

The cluster knows a pipeline's job by the subject of its token, for example `project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true`. The AWS roles trust the same subject.

GitLab's token lives as long as the job may run, so one is enough. GitHub's token ends after five minutes, and a bootstrap can take longer. On GitHub, `oc` therefore calls `scripts/github-cluster-token.sh`, which fetches a token for each call, and a new one if a long call outlives it.

## Set it up

After these steps, the pipeline signs in with tokens that end by themselves, and nobody has to store, change or pass on an administrator's password.

1. Make sure that Red Hat's service can reach two public addresses of your GitLab: `/.well-known/openid-configuration` and `/oauth/discovery/keys`. AWS needs the same two. GitHub's are public.
2. Write down the subject of the apply job's token, without a `deployment_tier` at its end. On GitLab, [two test jobs print it](forge-settings.md#see-what-a-jobs-token-says); it is the value of `gitlab.subject` in `trust.tfvars`. The jobs also print the issuer, and `issuer` must be exactly that value. On GitHub, write after `repo:` the value of `repo_claim` from `trust.tfvars`, which has names or numbers. After `workflow_ref:` and in `job_workflow_ref`, always write `<owner>/<repository>` with names.
3. Write down the GitLab project ID or GitHub repository ID. GitLab shows it on the project's overview, and on GitHub `gh api "repos/<owner>/<repository>" --jq .id` prints it.
4. Put the block `sign_in` into `cluster.tfvars` before the first plan:

```hcl
# Purpose: in clusters/<name>/cluster.tfvars, before the cluster is created: who may sign in, and how.
# Common failure: a slash at the end of the issuer. The cluster compares it letter by letter with the token.
sign_in = {
  issuer   = "https://gitlab.example.com"
  pipeline = "project_path:platform/clusters:ref_type:branch:ref:main:ref_protected:true"

  # The cluster refuses every token without these. Leave them out if people sign in through this issuer.
  required_claims = {
    project_id        = "42"
    ref_protected     = "true"
    ci_config_ref_uri = "gitlab.example.com/platform/clusters//.gitlab-ci.yml@refs/heads/main"
  }

  # audiences   = ["<client-id-of-the-command-line>"] # when people sign in through this issuer
  # first_admin = 2                                   # one more temporary administrator, when the pipeline has lost its right
  # Only if GitLab's certificate comes from an authority of your own:
  # issuer_ca = <<-EOT
  #   -----BEGIN CERTIFICATE-----
  #   ...
  # EOT
}
```

On GitHub, name the workflow files instead:

```hcl
# Purpose: the same for GitHub. repository_id is a must: every repository in the world gets tokens of this issuer.
# Common failure: naming plan.yml. Then a job that nobody has released is the administrator.
sign_in = {
  issuer   = "https://token.actions.githubusercontent.com"
  pipeline = "repo:platform/clusters:ref:refs/heads/main:workflow_ref:platform/clusters/.github/workflows/apply.yml@refs/heads/main"
  required_claims = {
    repository_id    = "42"
    job_workflow_ref = "platform/clusters/.github/workflows/cluster-access.yml@refs/heads/main"
  }
}
```

5. Run plan, apply, bootstrap and verify as usual. The temporary administrator that apply takes ends after four hours, so bootstrap must finish within that time. With a private API and a runner outside the VPC's range, attach the [additional security group](network-prerequisites.md) in the same time.

What the values protect:

- **`project_id` and `repository_id`:** the number stays with the project when its path changes. Without it, somebody who gets the old path after a rename is an administrator until the next bootstrap. The number protects only the cluster's API. Argo CD reads from an address with the path, and AWS checks the token's subject, which names the path (on GitLab.com also the project's number).
- **`ci_config_ref_uri`** (GitLab) names the pipeline file and its branch. Without it, a Maintainer can point *CI/CD configuration file* to a file that nobody has reviewed.
- **`job_workflow_ref`** (GitHub) names the only workflow file that may call the cluster.
- **Every character counts.** With a space, a wrong capital letter or a missing port, the cluster refuses every token.
- **`project_id` or `repository_id` must be there.** The plan refuses `sign_in` without this number. But the plan does not notice if another claim is missing, or if `pipeline` names `plan.yml`. Read these lines yourself. The only exception is a GitLab of your own through which people sign in, with their client in `audiences`. GitHub.com and GitLab.com have one issuer for all their customers.

## How people get in

Whether your engineers can sign in to such a cluster at all depends on the system that holds their accounts. Agree on this with the team for identity and access before you create the cluster:

| Your people sign in through | What follows |
|---|---|
| Your own GitLab, a few administrators | The same issuer, **without `required_claims`.** Red Hat's setting asks them of every token, and a person's token carries none of them. Each person gets rights by their number at GitLab |
| Your company's identity provider | Not with this example: its plan accepts only GitLab's or GitHub's subjects. The provider would have to be the one issuer, and each job would first have to exchange its forge's token there. Until you build that, create the cluster with the password and add your provider to it |
| GitHub.com or GitLab.com | Not possible. GitHub's issuer signs in no people. On GitLab.com, you need `required_claims` to keep other customers' projects out, and no person's token carries these claims, so they keep your own people out as well. The pipeline alone runs such a cluster. A person gets in only as a temporary administrator, also for one look at a log |

These steps set up the sign-in through your own GitLab, with GitLab CE 19.6 and `oc` 4.21.9. `oc` calls this sign-in experimental, so try it on a test cluster first.

1. Let a GitLab administrator create an application (**Admin > Applications > Add new application**) with the scope `openid` and the redirect URI `http://localhost:8080`, exactly so. Untick **Confidential**, which GitLab ticks at first. Put its client ID into `audiences`, then plan and apply.
2. Let the tokens for people live longer. GitLab's default is two minutes, and `oc` can renew a token only once, so the browser would open about every four minutes. The setting counts for all applications of your GitLab:

```ruby
# Purpose: in /etc/gitlab/gitlab.rb, then "gitlab-ctl reconfigure": a person's sign-in lasts longer than four minutes.
# Common failure: forgetting the price. Somebody whom you block at GitLab can still use the cluster for up to an hour.
gitlab_rails['oidc_provider_openid_id_token_expire_in_seconds'] = 3600
```

3. Sign in with `oc`:

```bash
# Purpose: a person signs in to a cluster that accepts GitLab's tokens. oc prints an address of this machine; open it.
# Common failure: a client ID that is missing in "audiences". The browser says "Authorized", and oc "401 Unauthorized".
oc login "<api-address>" --exec-plugin=oc-oidc --issuer-url=https://gitlab.example.com \
  --client-id="<client-id>" --callback-port=8080 &&
  oc auth whoami
```

4. Give rights to the whole name that the last command prints, for example `https://gitlab.example.com#1234`: the issuer and the person's number at GitLab. The number alone gives no rights. Put the `ClusterRoleBinding` into the cluster's Git folder, so that somebody reviews each one.

When a person leaves, block them at GitLab and take their `ClusterRoleBinding` out of Git on the same day. When you have finished on a laptop, delete `~/.kube/cache/oc`; `oc logout` leaves the tokens there.

If people sign in, `required_claims` must be left out. The cluster then checks only the project's path, the branch and its protection, not the project's number or the pipeline file. So keep these rules:

- **Leave *CI/CD configuration file* empty in the project's settings, and look at it regularly** ([`forge-settings.md`](forge-settings.md)). Whoever can change it can run jobs that nobody has reviewed, and these jobs are administrators of the cluster. So have few Maintainers.
- **Give no rights to `system:authenticated`.** Every project on your GitLab can ask for a token for this cluster. It then comes in as a user of this group without rights of its own, and gets each right that you give to the group.
- **Do not take GitLab's groups into the cluster.** Red Hat gives `cluster-admin` to each group called `cluster-admins`, and version 1.7.14 of the RHCS provider cannot put a prefix before group names. Whoever may create a GitLab group with this name would own the cluster. The example therefore reads the groups from a claim that no token has (`claim_mapping_groups_claim` in `terraform/cluster/access.tf`).
- **Leave the web console's client as it is.** Engineers use `oc`. The console runs with a made-up client, so nobody can sign in there. Without any client it does not start, and OpenShift may refuse the next minor version. Write no real client secret into `terraform/cluster/access.tf`: it would be in Git, and the file serves all clusters. For a sign-in to the console, first change the code so that it reads the secret from AWS Secrets Manager, and try it on a test cluster. The secret is then still in Terraform's state, which the plan role can read. Argo CD's web page needs a sign-in of its own.

## Who can become administrator of the cluster

With this list, your security team can check who could take over the cluster, although no password exists. Everybody in it can become an administrator at any time; the last ones can do so only for four hours:

- **Whoever decides what is on `main`.** The cluster checks the subject of the job's token, which names the project and the branch, and on GitHub also the workflow file. With `required_claims`, it also checks each claim that you list there, such as the pipeline file. It does not check the job's name, so each job on `main` can ask for a token. On GitLab, branch protection is the control, and Maintainers of the project and GitLab's administrators can change it. On GitHub Free, a private repository has no branch protection, so [everybody with write access](github-form.md) can push to `main`.
- **Whoever runs the runners' machines.** A runner sees the tokens of its jobs, and nobody can take a token back before it ends: after 100 minutes for bootstrap and 45 for verify on GitLab, after five minutes on GitHub.
- **Whoever has the issuer's signing key, or decides what the issuer's address answers.** For a GitLab of your own, that is everybody who can read [its backups and `gitlab-secrets.json`](running-gitlab-ce.md), and everybody who can change its server, its load balancer or its DNS name.
- **Whoever can merge to the cluster's GitOps folder, or has the password of Argo CD's `admin`.** Argo CD applies this folder and [can give rights in the cluster](https://docs.redhat.com/en/documentation/red_hat_openshift_gitops/1.20/pdf/managing_cluster_configuration/Red_Hat_OpenShift_GitOps-1.20-Managing_cluster_configuration-en-US.pdf). This is the same on a cluster with a password.
- **Whoever may administer the cluster at Red Hat.** The administrators of your Red Hat organization, the people with rights for this cluster and the pipeline's deploy service account can each take a temporary administrator. So can everybody who can read the deploy account's secret in AWS or take the deploy role, and with them the AWS account's administrators. Red Hat's support has its own access.
- **Whoever can read the cluster's secret in AWS, for four hours after an apply has taken a temporary administrator.** Of the pipeline's roles, these are the deploy role and the access role. The plan role cannot read it, because a plan runs without anybody's approval. On a cluster with a password, all three can read the secret for as long as the cluster lives.

The people in your `ClusterRoleBinding`s have the rights that you gave them. GitLab's administrators can take over any of these accounts, so ask for a second factor at GitLab.

## When the pipeline cannot help

You can still get into the cluster while GitLab or GitHub is down, because Red Hat gives you a temporary administrator without them. First look which case is yours:

| What is broken | The way in |
|---|---|
| The forge, its runners or the issuer is down, or a wrong issuer locks everybody out | A person takes a temporary administrator from Red Hat, as below. No forge is involved |
| The cluster still knows the job, but the job has lost its right | Raise `first_admin` in the cluster's file, then plan, apply and bootstrap |
| A wrong issuer or claim stands in the cluster's file | Correct it, then plan, apply and bootstrap. Plan and apply do not sign in to the cluster, so both still work. If bootstrap has never passed and the cluster is older than four hours, raise `first_admin` in the same change |

### Take a temporary administrator, and revoke it afterwards

```bash
# Purpose: the emergency way in, for a person who may administer this cluster at Red Hat and is signed in with rosa.
# Common failure: leaving out ">/dev/null". The first command prints the administrator's private key on the screen.
# An empty folder of your own keeps the key out of every repository.
umask 077
work="$(mktemp -d)" && cd "$work" && echo "The key's file will lie in $work" &&
  rosa create break-glass-credential -c "<cluster-name>" --username "<your-name>" --expiration 1h >/dev/null
```

Then look with `rosa list break-glass-credentials -c "<cluster-name>"` until your entry says `issued`. Allow a minute or two. The list also shows the ID that the next command needs:

```bash
# Purpose: write the sign-in into a file and try it. The file is good when its first line begins with apiVersion.
# Common failure: adding --region. rosa then writes a warning into the file, and oc says "control characters are not allowed".
rosa describe break-glass-credential "<id>" -c "<cluster-name>" --kubeconfig >emergency.kubeconfig &&
  oc --kubeconfig emergency.kubeconfig get clusterversion
```

When you are done, first ask everyone who still uses such a sign-in, because the next command ends every temporary administrator of this cluster, also a colleague's and the pipeline's:

```bash
# Purpose: end the emergency sign-in. rosa asks once before it does so.
# Common failure: stopping here. It can take some minutes, so list the sign-ins again until yours says "revoked".
rosa revoke break-glass-credentials -c "<cluster-name>" && rm emergency.kubeconfig
```

If a step fails after the first one, do not create a second sign-in. Revoke the first one in the same way.

If bootstrap has not run since the last apply, raise `first_admin` afterwards, because the pipeline's temporary administrator is gone too. Revoking does not take back what somebody has made in the cluster. So look for a new `ClusterRoleBinding` that is not in Git.

Let both engineers practice these steps on a test cluster, with the clean-up. They need [`rosa`](https://docs.aws.amazon.com/rosa/latest/userguide/getting-started-hcp.html), the right role at Red Hat, and for a private API a way into the network.

To build a lost cluster again, the forge must work, because the first bootstrap runs in the pipeline. If you lose GitLab and the cluster together, restore GitLab and its runners first, from the backup. Do not install a new GitLab at the same address while clusters still trust it. Its numbers for people and projects begin again, so somebody else would get the rights of an old number.

## Later changes: a new project path, address or sign-in value

The cluster and AWS compare a token with fixed values, so a new project path or a new GitLab address locks the pipeline out until you have changed both sides.

### The project's path changes

From the rename until the new trust is applied, AWS refuses every job, also a destroy. So choose a time when no job runs, and go in this order:

1. Rename the project. **Give the old path to nobody** until you have finished with all clusters, also if no people sign in. The trust policies in AWS and Argo CD's address still name it.
2. Let an administrator apply the new subject in `terraform/pipeline-trust/` at once.
3. Change the address in Argo CD's secret in AWS.
4. In one merge request, change for every cluster `pipeline`, `repoURL` in `root-application.yaml`, and `ci_config_ref_uri` on GitLab or `job_workflow_ref` on GitHub. On GitLab, also change `project_url` in `.gitlab-ci.yml`, so that the guard accepts the new path.
5. Plan, apply and bootstrap each cluster. The apply takes a new temporary administrator, and the bootstrap gives the rights to the new subject.

### GitLab's address changes

First let AWS trust the new address ([`running-gitlab-ce.md`](running-gitlab-ce.md#move-gitlab-to-a-new-address)). The cluster trusts one issuer at a time, so nobody can sign in from the moment when GitLab changes its address until apply and bootstrap have finished. Plan a time for it, take a temporary administrator first, and move one cluster after another:

1. Add a `ClusterRoleBinding` with each person's new name beside the old one, because the name begins with GitLab's address. Wait until Argo CD has put the new ones into the cluster. Keep the old ones until step 3.
2. Change `issuer`, `ci_config_ref_uri`, `project_url` and `repoURL` in one merge request, and the address in Argo CD's secret in AWS. Then plan, apply and bootstrap.
3. Let each person sign in once with the new address and try something that needs their rights. When this works for everybody, take the old names out. Keep the old DNS name until bootstrap has run on every cluster, because Argo CD reads from it until then.

If no people sign in through GitLab, you can also give the jobs' tokens [an issuer address of their own](running-gitlab-ce.md#avoid-this-with-an-issuer-address-of-its-own), which stays when the server moves.

### A value inside `sign_in` changes

The plan gate does not refuse such a change, but writes a line that begins with `Look:`. It refuses only to add the whole block or to take it away. Check every character, because a wrong value shuts everybody out. If you change only `pipeline`, Terraform reports "no changes". Release the plan all the same: the apply takes a new temporary administrator, and with it bootstrap gives the rights to the new subject.

### Before a destroy

Look for the applications' volumes and load balancers ([`removing-a-cluster.md`](../operations/removing-a-cluster.md)). If no person has access to the cluster, take a temporary administrator for that.

## What to watch

With these four checks, you notice when somebody opens a way into the cluster that nobody has planned:

- **The deploy service account's secret in AWS.** It opens the cluster for as long as the cluster lives. CloudTrail records each `GetSecretValue`. Build an alarm on it for every caller except the deploy role, for example with a metric filter in CloudWatch Logs.
- **Temporary administrators.** Compare `rosa list break-glass-credentials -c "<cluster-name>"` with the IDs in the logs of the apply jobs, and ask about each one that you cannot explain.
- **The forge's settings:** branch protection, the right to merge, and the path of the CI/CD configuration file.
- **Lines that begin with `Look:`** in a plan.

## When something goes wrong

You can repair each of these errors without building the cluster again:

- **Apply ends with `Red Hat gave no temporary administrator`.** The cluster exists. Start a new plan and release it, even if it says "No changes": the last step of apply asks again.
- **Bootstrap says that the temporary administrator has expired.** Raise `first_admin` by one, then plan, apply and bootstrap.
- **Bootstrap or verify prints `accepts the ID token of its pipeline's job and no password`.** You ran it from a terminal. On a cluster without a password, both run only in the pipeline. [Destroy from a terminal](../operations/removing-a-cluster.md#from-a-terminal) works.
- **A person cannot sign in with `oc`:**
  - `The redirect URI included is not valid`: the application at GitLab or `--callback-port` does not say `http://localhost:8080`. `127.0.0.1` does not work.
  - `invalid_client`: the application is marked "Confidential".
  - `issuer did not match`: the issuer has a slash at its end.
  - `401 Unauthorized`, although the client ID is in `audiences`: the cluster's file still has `required_claims`, which no person's token carries. Read the rules in "How people get in" before you take it out.
- **Several browser windows open at once.** The token had ended, and each command asked for a new one. Run one `oc` command first, then the others.
- **Apply says that the external auth provider exists already.** Red Hat's answer to the create was lost. Add an `import` block for `rhcs_external_auth_provider.this[0]` with the ID `<cluster-id>,sign-in`. Give it a `for_each` that is empty for all other clusters, so that their plans still pass. After the apply, take the block out again.
- **Destroy fails at the external auth provider.** Red Hat returned an error while the cluster still exists. Run destroy again.
