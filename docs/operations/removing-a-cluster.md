# Removing a cluster: what is checked, what can be left, and what to do then

This page shows how you remove a cluster and make sure that nothing stays behind that costs money. The destroy job does most of the work. Some resources in AWS can stay, though, and you pay for them until you find and delete them.

## Before you start: what goes, what stays, and the order of the steps

Make a list of the cluster's resources before the destroy. With it, you can check each one afterwards, when Terraform no longer knows them.

Destroy removes everything that `terraform/cluster/` has created: the cluster, its worker pools, the eight AWS roles of its own components (the *operator roles*), the OIDC provider through which these components sign in to AWS, with its configuration at Red Hat, and the secret with the administrator's sign-in. These things stay, and some of them cost money:

- the VPC with its subnets and NAT gateways, which this example never creates;
- the state bucket, the pipeline's roles, the Red Hat secrets and the billing alarm;
- the cluster's folder in Git. Destroy needs it, and it can stay, because only a person can start the lifecycle pipeline. If the cluster will not come back, delete the folder after the destroy and its check, and take the name out of the pipeline's list and out of `cluster_names` in `terraform/pipeline-trust/`, the folder that creates the pipeline's roles. Two exceptions: keep the folder `clusters/demo/`, because the tests read it, and leave the last name in `cluster_names`, because this list must not be empty. If no cluster follows, remove the whole setup, [on GitLab with a script](../setup/first-setup.md#remove-the-setup-again) or [on GitHub by hand](../../README-example.md#remove-everything-again).

Use Bash. Replace each `<name>` placeholder with its value before pasting a command.

This command lists the type and the ID of each resource in Terraform's state. It prints no secret. Save the list outside the runner. If you see an error above an empty list, the state could not be read, so repeat the command before you go on.

```bash
# Purpose: what destroy will remove, by type and ID. It reads and changes nothing.
# Common failure: printing the whole state. It holds the administrator's password in clear text.
(
set -o pipefail
aws s3 cp --region "<state-region>" "s3://<state-bucket>/clusters/<cluster-name>/terraform.tfstate" - |
  jq -r '.resources[] | select(.mode == "managed") | .type as $type | .instances[].attributes.id | "\($type) \(.)"'
)
```

If the list has roles but no line `rhcs_cluster_rosa_hcp`, read [A create that was cut off](#a-create-that-was-cut-off) first.

Then go in this order:

1. Let the applications give back their disks and load balancers while the cluster still answers (next section).
2. Switch off delete protection: set `delete_protection = false` in `cluster.tfvars`, then merge, plan and apply. It is on by default. For a test cluster with an end date, set it to `false` from the start.
3. Look at the commit of the pipeline in which you start the destroy job. An older pipeline runs older code.
4. Run the job `destroy` with `destroy <cluster-name>` in the field `confirm`. It plans the destroy and carries it out at once, without a second question.

If GitLab or GitHub is down, follow [From a terminal](#from-a-terminal) instead of steps 2 to 4.

Allow about 30 minutes: 15 to 20 for the removal and up to ten for the check. Warnings with `status is 400` about worker pools, such as "A hosted cluster requires at least 2 replicas", are normal: Red Hat keeps at least two workers while the cluster stands, and the pools go together with it. What counts is the last check, for leftovers. Keep the job's time limit at 170 minutes. The provider alone can wait up to 90 for the cluster (`destroy_timeout`), and the job's sign-in to AWS ends after 180. A shorter limit can end the job with a state that is half empty.

On OpenShift 4.22, expect that the job ends red although the cluster is gone, because one security group stays in AWS. The job prints the commands with which you delete it ([what to look at first](#what-can-be-left-behind)).

## Disks and load balancers of the applications

A disk or a load balancer that an application has ordered can stay on your AWS bill after the cluster is gone, because Terraform does not know it. A persistent volume is such a disk, and a Service of type `LoadBalancer` is such a load balancer. Operators order them too. OpenShift Pipelines, for example, creates a volume for its results by itself.

List them while the cluster still answers. If you see an error above an empty list, the cluster did not answer, so stop there. Sign in as administrator ([the command](day2-and-production.md#when-gitlab-github-or-your-identity-provider-is-down)). On a cluster without a password, use your own role or [a temporary administrator](../setup/sign-in-without-a-password.md#when-the-pipeline-cannot-help):

```bash
# Purpose: what the applications and the operators ordered from AWS. It reads and changes nothing.
# Common failure: asking after the cluster is gone. Then nobody can say which disk belonged to which application.
(
set -e
set -o pipefail
oc whoami --show-server   # this must be the address of the cluster that you want to remove
oc get services -A -o json | jq -r '.items[] | select(.spec.type == "LoadBalancer")
  | [.metadata.namespace, .metadata.name, ([.status.loadBalancer.ingress[]? | (.hostname // .ip // "unknown address")] |
    if length == 0 then "no address yet" else join(", ") end)] | @tsv'
oc get persistentvolumes -o json | jq -r '.items[]
  | [.spec.claimRef.namespace, .spec.claimRef.name, .spec.persistentVolumeReclaimPolicy, .spec.csi.volumeHandle // "another driver"] | @tsv'
)
```

- Leave `router-default` in `openshift-ingress` alone. It belongs to the cluster and goes with it.
- Ask the owner of the data before you delete a PVC whose reclaim policy is `Delete`, because the disk is then gone for good. A volume with `Retain` stays in AWS, and you delete it by its volume ID.
- If Argo CD manages the application, delete it in Git first. Otherwise Argo CD creates the Service or the PVC again.
- Before you delete anything, run `oc whoami --show-server` once more. `oc` talks to the cluster of your last sign-in.
- Delete the Services first, then the workloads, then the PVCs. A PVC waits until no pod uses it.
- Look in AWS too, before you delete and after it. Before, `aws ec2 describe-volumes --region "<region>" --volume-ids "<volume-id>"` must show the disk, and `aws elbv2 describe-load-balancers --region "<region>"` or `aws elb describe-load-balancers --region "<region>"` must list the address of the load balancer. If they do not, you are in the wrong AWS account or Region. Afterwards, the disk must answer `InvalidVolume.NotFound`, and neither list may show the address.

**Do not leave this to the service.** HyperShift, the software behind it, can remove volumes and load balancers when it deletes a cluster. But:

- It deletes volumes with the policy `Delete` without asking the owner of the data.
- It does this through the cluster's API. By [its source code](https://github.com/openshift/hypershift/blob/main/control-plane-operator/hostedclusterconfigoperator/controllers/resources/resources.go), it skips the step if the API does not answer, and gives up after about ten minutes. The cluster is then deleted, and the resources stay in AWS.
- Volumes with `Retain`, and snapshots, stay until somebody deletes them. Those that the cluster's storage driver has made carry the cluster's tag, so the last check of destroy names them and ends red. Keep each one until its data is [restored](day2-and-production.md#data-from-a-snapshot) and tested, or until its owner gives it up, and then delete it by its ID. Until then, this red end is expected. A snapshot from a backup service or from the AWS console may lack the tag, and the check does not find it. So note the IDs of the volumes before the destroy, and ask with them: `aws ec2 describe-snapshots --region "<region>" --owner-ids self --filters "Name=volume-id,Values=<volume-id>"`.

## What destroy does, in order

If the job stops, the step tells you whether something is already gone: before step 6, the job removes nothing. It first makes sure that it has the right cluster, then removes it and looks for what is left:

1. It compares `confirm` with `destroy <cluster-name>`.
2. It plans the destroy and reads every resource anew, so it also sees changes that were made outside Terraform.
3. It stops and removes nothing if delete protection is on.
4. It prints the cluster's ID and the ID of the OIDC configuration at Red Hat. You need both to ask Red Hat afterwards, and the state no longer has them then.
5. It stops and removes nothing if a living cluster could lose its roles:
   - The state names another AWS account or Region than the one in which this run looks.
   - Red Hat does not show the state's cluster to this service account, and AWS still has its machines or endpoints.
   - The state's cluster is gone, or the state holds none, but Red Hat has another one with this name in this AWS account, or AWS has machines or endpoints with this name.
   - Red Hat or AWS gives no clear answer to these questions.

   If Red Hat no longer shows the cluster, the job repeats these questions for ten minutes, because a new cluster can take a moment to appear in the lists.
6. It carries out exactly this plan: first what depends on the cluster, then the cluster, then the operator roles and the OIDC provider, which Red Hat still needs for the removal.
7. It makes sure that the state is empty.
8. It asks AWS for everything that still has the tag `cluster` (from this example) or `api.openshift.com/id` (from ROSA). Never use a tag of your own that begins with `api.openshift.com/`, because Red Hat has reserved this beginning.

Try once on a test cluster whether the job really stops at steps 3 and 5.

## Who can say that a cluster is gone

An empty answer can also come from the wrong account or Region, while the cluster runs on and costs money. So ask Terraform, AWS and Red Hat, because each of them sees only a part:

- **Terraform** knows only what it has created, and not what the service has created in your VPC.
- **AWS** shows only resources with a tag, in one Region. This search does not cover IAM. There, the log of the destroy shows which roles and which OIDC provider were removed.
- **Red Hat:** the cluster's name and ID must be missing in `rosa list clusters --all`, and the ID of the OIDC configuration in `rosa list oidc-config`. Without `--all`, `rosa` lists only the clusters of the AWS account in which you are signed in. First compare the Red Hat organization in `rosa whoami` with the cluster's. An empty list from another organization proves nothing.

For AWS, you can rely on the answer of `scripts/left-behind.sh`, because it works like this:

- **An error never counts as "nothing found".** Every search for a tag goes through one function, which stops when AWS answers with an error or an incomplete list:

```bash
# Schematic: one tag read, where a failed read is never "nothing found"
region="$2" # the script's second argument: the cluster's region, from the destroy plan
tagged() { # tagged <key> <value>: what in the cluster's region carries the tag
  local answer
  answer="$(aws resourcegroupstaggingapi get-resources --region "$region" \
    --tag-filters "Key=$1,Values=$2" --output json)" ||
    { echo "AWS could not be asked about $1=$2: unknown, not empty" >&2; return 1; }
  # A page token still in the answer means the list is not complete.
  [[ -z "$(jq -r '.PaginationToken // ""' <<<"$answer")" ]] ||
    { echo "incomplete list for $1=$2" >&2; return 1; }
  jq -r '.ResourceTagMappingList[].ResourceARN' <<<"$answer"
}
```

- **It asks EC2 as well.** The search by tags can list deleted resources for hours. So the script asks EC2 for each instance, volume, snapshot, network interface, security group and endpoint. It takes one off the list only if EC2 clearly says "not found" or that it has ended. Resources of other kinds stay on the list until the search no longer shows them.
- **It keeps two lists,** one with what carries the cluster's ID and one with what carries only its name. A cluster that was created again has the same name. Another team can use the tag `cluster` with the same value, too. So before you delete anything from the second list, make sure that no cluster of this name exists or is being created, and compare it with your list from before the destroy.
- **It waits** up to ten minutes before it fails, because some resources go by themselves. The one security group and what you keep do not, so with them it always takes the ten minutes. `ABSENCE_WAIT_SECONDS` changes that.
- **It only reads.** The deploy role has `tag:GetResources` and a few `ec2:Describe*` rights for it. None of them returns the content of a disk or a secret.

If you need a stricter proof, take the list from before the destroy and ask the AWS service of each resource for its ID.

## What can be left behind

Some of these leftovers cost money, and some keep you from deleting the VPC, so look for each of them after a destroy:

- **The security group of the PrivateLink endpoint** can stay behind. On OpenShift 4.22, expect it after each destroy. On 5.0, look whether yours leaves one. It costs nothing, but you cannot delete the VPC while it exists. The service deletes its endpoint and sends no request to delete the group, so waiting does not help. It looks like a known HyperShift bug: [a first fix](https://github.com/openshift/hypershift/pull/7868) is in OpenShift 4.22, but [a second fix](https://github.com/openshift/hypershift/pull/9517) may not be in your version yet. Run the read commands that the job prints. Delete the group by its ID, with the printed command, only if no network interface uses it, no other security group refers to it and no other VPC uses it. An error is not an empty list.
- **The PrivateLink endpoint itself** stays behind now and then. It holds a subnet and costs money by the hour. You recognize it by the tag `api.openshift.com/id` with your cluster's ID; leave all other endpoints alone. Delete it by its ID when Red Hat no longer lists the cluster.
- **Disks with the policy `Retain`, and snapshots,** cost money by their size until somebody deletes them. Ask the owner of the data first ([why](#disks-and-load-balancers-of-the-applications)).
- **The OIDC configuration at Red Hat** can stay although the cluster is "not found". This example creates one for each cluster, so delete it with `rosa delete oidc-config --oidc-config-id "<id>" --mode auto` and the ID that the job has printed. Then `rosa list oidc-config` must answer without an error and no longer show the ID, because the command says "has been removed" even if Red Hat has refused.
- **Two keys that AWS made,** `aws/ebs` and `aws/secretsmanager`, appear in a Region when it holds its first disk or secret. They stay for good and cost nothing, so leave them.
- **KMS keys,** if you create some yourself. AWS deletes a key only after a waiting period, so "Pending deletion" does not mean gone.

If the VPC is in the same Terraform root as the cluster, leftovers make the deletion of the VPC fail, and you notice. Here the VPC is separate, so you notice only through the check.

AWS Secrets Manager normally keeps a deleted secret for 7 to 30 days. This example deletes the administrator's secret at once, so that you can use the cluster's name again.

## When the destroy job ends red

A red job can mean that the removal has stopped, or only that something is left in AWS. Find out which it is before you delete anything by hand, so that you never delete parts of a cluster that still runs.

Look first for one of these cases:

- **The first error is `Error acquiring the state lock`:** start with steps 1 and 2 of [the section about the lock](#a-create-that-was-cut-off). If a job still works with this state, stop and let it end.
- **The state is lost or damaged:** bring back [its last good copy](day2-and-production.md#if-the-state-is-damaged-or-gone).
- **The job could not read something from AWS,** for example the account, the list of machines or the state of one resource: check that the job signed in to the AWS account of this cluster and that its role may make this read. Then start the job again. Until the read works, delete nothing by hand, because nobody knows yet what still belongs to the cluster.
- **The removal of the setup could not list what the state bucket holds:** check that the bucket belongs to this AWS account and that your role may list its objects and their versions. Then run the same step again. Keep the bucket until you have seen the list, because it holds the last copy of every state.

In all other cases, two questions lead you to the next step:

```mermaid
%%{init: {
  "theme": "base",
  "themeVariables": {
    "primaryColor": "#1e40af", "primaryTextColor": "#1e293b", "primaryBorderColor": "#1e3a8a",
    "secondaryColor": "#047857", "secondaryTextColor": "#1e293b", "tertiaryColor": "#7c3aed",
    "tertiaryTextColor": "#1e293b", "lineColor": "#475569", "textColor": "#1e293b",
    "mainBkg": "#f8fafc", "nodeBorder": "#64748b", "titleColor": "#1e293b",
    "clusterBkg": "#f1f5f9", "clusterBorder": "#94a3b8",
    "edgeLabelBackground": "#f1f5f9", "fontSize": "14px",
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
    classDef plain fill:#f8fafc,stroke:#64748b,color:#1e293b,rx:8,ry:8
    RED["Destroy job is red"]:::pipe --> STATE["Read the exact<br/>Terraform state"]:::person
    STATE -->|"read failed"| STOP["Stop; check identity<br/>and state location"]:::plain
    STATE -->|"resources remain"| RETRY["Check that nothing else<br/>runs; repair and rerun"]:::person
    STATE -->|"state is empty"| RH["Read the exact<br/>cluster at Red Hat"]:::person
    RH -->|"listed or uncertain"| STOP
    RH -->|"confirmed absent"| OWNER["Check AWS owner,<br/>use and cluster ID"]:::person
    OWNER --> DEL["Delete only confirmed<br/>unused leftovers"]:::person
    DEL --> CHECK["Recheck AWS<br/>and Red Hat"]:::person
```

*Ask Terraform's state first, then Red Hat, and only then delete by hand.*

1. **Does this cluster's state still list resources?** Ask with the command from "Before you start". It names the cluster in its address and prints nothing if the state is empty. An error is not an empty state. If it lists something, make sure that no destroy is still running, and read in the log why the job stopped:
   - **Delete protection is on:** switch it off first, then run destroy again.
   - **The state names another account or Region:** sign in to the cluster's own account. If somebody changed the Region in `cluster.tfvars`, put the old one back with a merge.
   - **Red Hat does not show the cluster:** look for its ID with `rosa list clusters --all`, in the cluster's own Red Hat organization. If the cluster is there, the job uses a service account of another organization. If it is really gone, wait until AWS has ended its machines, delete an endpoint that is left by its ID, and run destroy again.
   - **Red Hat has a cluster that the state does not hold:** go on with the next section.
   - **Another error:** repair it, and run destroy again.
2. **Does Red Hat still list the cluster?** Ask with `rosa list clusters --all`, after `rosa whoami` has shown the cluster's Red Hat organization. If it does, although the state is empty, **delete nothing.** What the log calls leftovers can then be the machines and disks of a living cluster. The destroy probably looked in a wrong bucket, Region or AWS account. Its log then says `none in state` for the cluster's ID.

### If only something in AWS is left

If the state is empty and the cluster is gone, look at each resource that the log names: who made it, and what uses it? Delete only what belongs to this cluster. A volume or a snapshot can be the last copy of an application's data, also when nothing uses it, and nobody can undo its delete. So keep it until the data is [restored](day2-and-production.md#data-from-a-snapshot) and tested, or until its owner gives it up. Before you delete a security group, run the check with the cluster's ID from the log: `scripts/left-behind.sh "<cluster-name>" "<region>" "<cluster-id>"`. It prints a delete command only if AWS confirms that the group belongs to this cluster, and questions to answer before you use it. When everything is deleted, run the check once more.

- **Do not run destroy again after the line `Terraform state holds no resources`.** It would no longer know the cluster's ID, and it fails even if nothing is left.
- **Give the check the cluster's ID,** from the first log. Without it, the check can end green although it has not looked for what the service made.
- **Run the check in the cluster's AWS account and Region.** Look at `aws sts get-caller-identity` first, and take the Region from the first log. In another place, the check finds nothing and ends green.
- **If no cluster was ever created,** there is no ID. Look for the name in `rosa list clusters --all` instead.

Keep the log of the destroy. With the cluster's ID from it and a sign-in to AWS, you can run the check again weeks later, for example when a charge surprises you.

## A create that was cut off

After a create job was killed, you may be paying for a cluster that Terraform does not know. Terraform writes a new cluster into the state only after it has waited for it, up to two hours after the start. If the job is killed before that, for example because its machine goes away, the state holds the roles and no cluster. If an earlier cluster with this name was deleted outside Terraform, the state can still name that one. Red Hat goes on building the new cluster.

The destroy job looks for such a cluster, because the cluster needs the roles. Just after the cut, Red Hat and AWS may not show it yet, so the job asks both for ten minutes before it removes any role. `CREATE_SETTLE_SECONDS` can make that time longer, but not shorter.

- **If one of them shows the cluster,** the job stops, says so and removes nothing. Continue with the steps below.
- **If neither shows it in that time,** the job removes the roles. A cluster could still appear later, without its roles and on your bill. So an hour later, run `rosa list clusters --all` once more, and start at step 3 if the name is there.

Remove the cluster first:

1. Make sure that no job runs for this cluster. If the runner's machine is still there, Terraform must not run on it any more either: a job that GitLab shows as failed can go on there.

   The opposite happens too: the machine is gone, and GitLab still shows the job as running. The job then holds the cluster's queue, and the next plan or destroy waits behind it as `waiting for resource`. GitLab ends such a job by itself, but that can take more than an hour. To go on sooner, select *Cancel* on the job's page. If the job stays at `canceling`, a Maintainer ends it with [*Force cancel*](https://docs.gitlab.com/ci/jobs/#force-cancel-a-job). A job that waited behind it can then start by itself. A plan ends red at the lock of step 2, and that is harmless. Cancel a job that would change something.

   Release no new plan, because it would create a second cluster. The plan and apply jobs stop by themselves only when Red Hat lists the first one.
2. Take away the lock that the killed job has left on the state. Until then, each job waits five minutes and ends red with `Error acquiring the state lock`, before it can say anything about the cluster. The message names the lock's ID, the path of the state, who took the lock and when. The path must be this cluster's, and the time that of the killed job. Then sign in to AWS as an administrator and set the variables as in step 2 of [From a terminal](#from-a-terminal). Point your folder at this cluster's state, and take the lock away:

   ```bash
   # Purpose: remove the lock that a killed job has left on one cluster's state.
   # Common failure: a job still works with this state. Make sure of step 1 first.
   cluster='<cluster-name>'
   terraform -chdir=terraform/cluster init -reconfigure -lockfile=readonly \
     -backend-config="bucket=$STATE_BUCKET" -backend-config="region=$STATE_REGION" \
     -backend-config="key=clusters/$cluster/terraform.tfstate" -backend-config=use_lockfile=true &&
     terraform -chdir=terraform/cluster force-unlock '<lock-id>'
   ```

   If Terraform says that there is no lock, somebody else has removed it. Then look once more that no job is still running, and go on.
3. Sign in with `rosa` to the cluster's Red Hat organization. Take the cluster's ID from the job's message. A killed job has perhaps not named it: then find the cluster by its name in `rosa list clusters --all`. Look at it with `rosa describe cluster --cluster "<cluster-id>"`: the AWS account must be yours. Write down the ID and the address of the OIDC configuration, because you need both again below. Then run `rosa delete cluster --cluster "<cluster-id>" --watch`. If Red Hat refuses because of delete protection, switch it off as in step 4 of the next section.
4. When `rosa list clusters --all` no longer shows the cluster, run destroy again. It removes the roles, the OIDC provider and the rest.
5. That job did not know this cluster's ID, because the state never held it, and usually ends red for this reason. So run the check with it: `scripts/left-behind.sh "<cluster-name>" "<region>" "<cluster-id>"`.
6. Look for AWS roles that are missing in the state. If the create was cut off in its first minutes, Terraform had perhaps not saved them yet, and then destroy does not know them. Run the commands in [If Terraform's state is lost](#if-terraforms-state-is-lost) with the address from step 3. The eight roles and the OIDC provider must each answer `NoSuchEntity`. The secret `rosa/<name>/admin` must be gone, too, or no new cluster can have this name. What is still there, you delete as that section says.

You cannot take such a cluster over with `terraform import`, because an import does not bring back the administrator's settings. After every create that has failed, look for the cluster's ID in Terraform's state and at Red Hat before you decide. If the state holds the cluster, you can finish the create. If only Red Hat has it, remove it first ([both ways](../../README-example.md#recover-a-partial-create)).

Practice this removal on a test cluster before you depend on it.

## From a terminal

When GitLab or GitHub is down, an administrator can still remove a cluster, so an outage does not keep it on your bill. Use Bash, and replace each `<name>` with its value before you paste a command. You need:

- **the repository** on your machine, with Bash, `make`, `jq` 1.7 or newer, and the tools from `scripts/install-tools.sh`. That script is for Linux. On a Mac with Apple silicon, install Terraform 1.15.4 and the AWS CLI yourself beforehand, and type `bash` in the terminal first;
- **an administrator's sign-in to AWS** that is valid for three hours, like the job's own. Use your own sign-in, because the pipeline's deploy role trusts only the forge;
- **Red Hat's program `rosa`,** which you [install yourself](../setup/first-setup.md#1-set-the-names-once) and sign in with your own Red Hat account.

1. Take the newest commit of the default branch that you can get, without changes of your own. Keep such a copy on your machine, because you cannot fetch it on the day when the forge is down. The script needs the cluster's folder; what it destroys is decided by the state.
2. Set the pipeline's variables: `export AWS_REGION="<region>" STATE_BUCKET="<bucket>" STATE_REGION="<region>" RED_HAT_DEPLOY_SECRET_ID="<name of the secret>"`. The values are in `ci/lifecycle.gitlab-ci.yml`, with [several accounts](../setup/several-accounts.md) in the `.gitlab-ci.yml` of the account's project, and on GitHub in the variables of the repository. While GitHub is down, you cannot read them there, so write these values down beforehand, beside your emergency contacts. Then run `unset RHCS_CLIENT_ID RHCS_CLIENT_SECRET RHCS_TOKEN RHCS_URL`. If they are set, the script signs in to Red Hat with them, and not with the deploy service account from AWS.
3. Make sure that you are in the right place. `aws sts get-caller-identity` must show the cluster's AWS account. Run the command from [Before you start](#before-you-start-what-goes-what-stays-and-the-order-of-the-steps) again, this time with `"$STATE_REGION"` and `"$STATE_BUCKET"` in it. It must list the cluster's resources. If AWS refuses the read, change nothing until it answers. If there is no state, go on with [the next section](#if-terraforms-state-is-lost). As long as the cluster still answers, let the applications [give back their disks and load balancers](#disks-and-load-balancers-of-the-applications).
4. Switch off delete protection with `rosa edit cluster --cluster "<cluster-id>" --enable-delete-protection=false`. Take the ID from the line `rhcs_cluster_rosa_hcp` of that list, or after a create that was cut off, from Red Hat's own list. Then read the setting with `rosa describe cluster --cluster "<cluster-id>"`, even if the command has ended with an error: it sends two requests, and the first one may have changed the setting already. Go on only when it shows that the protection is off. This replaces the reviewed change of the file, because destroy asks the live cluster. If you do not remove the cluster after all, switch the protection on again.
5. Run `CONFIRM="destroy <name>" make "cluster.<name>.destroy"` and keep its output. Do not put `CONFIRM` into the `export`: it would stay in the terminal and answer the question of the next destroy, too. Prefer this command to `rosa delete cluster`, because it also cleans up Terraform's state and the IAM roles.

Keep the laptop awake and online until the end. If Terraform cannot save the state, for example because the sign-in has ended, it writes `errored.tfstate` into `terraform/cluster/`:

- Sign in again, and save it at once with `terraform -chdir=terraform/cluster state push errored.tfstate`. Never add `-force`.
- If the push says that the state is locked, make sure that no job runs for this cluster. If you cannot know this because the forge is down, leave the lock and keep the file. Otherwise remove the lock with `terraform -chdir=terraform/cluster force-unlock "<lock-id>"`, with the ID from the message, and push again.
- Run nothing for another cluster before that, because the file goes to the cluster for which this folder was used last. If you did, first set the folder back, and push only when this command has ended without an error:

```bash
# Purpose: point the folder at this cluster's state again.
terraform -chdir=terraform/cluster init -reconfigure -lockfile=readonly \
  -backend-config="bucket=$STATE_BUCKET" -backend-config="region=$STATE_REGION" \
  -backend-config="key=clusters/<name>/terraform.tfstate" -backend-config="use_lockfile=true"
```

- When the push has succeeded, delete the file, because it contains secrets.

Allow about 30 minutes. The last lines of the output name what is left, on OpenShift 4.22 normally one security group. Delete it as described [above](#if-only-something-in-aws-is-left). Let two people practice all of it, above all step 4, on a test cluster before the day when you need it.

### If Terraform's state is lost

Even without its state, you can remove a cluster step by step and by exact names, so that the other clusters stay as they are. First try to bring back an older copy of the state ([`day2-and-production.md`](day2-and-production.md#if-the-state-is-damaged-or-gone)). That guide ends with a new pipeline. While the forge is down, go back to step 3 above instead, which must now list the cluster's resources. Only if there is no older copy, remove the cluster by hand, and practice that once on a test cluster before:

1. Look where you are signed in. `aws sts get-caller-identity` must show the cluster's AWS account, and `rosa whoami` its Red Hat organization. In another account, everything below looks as if it were gone already.
2. Let the applications give back [their disks and load balancers](#disks-and-load-balancers-of-the-applications), and switch off delete protection as in step 4 above. `rosa list clusters --all` shows the cluster's ID.
3. Write down now what nobody can ask for after the removal: the cluster's ID, the address of its OIDC configuration from `rosa describe cluster`, and that configuration's ID. The ID is the last part of the address; compare it with `rosa list oidc-config`. If the cluster has an administrator's password in AWS, also write down the full ARN of its secret `rosa/<name>/admin`.
4. Run `rosa delete cluster --cluster "<cluster-id>" --watch`, and wait until `rosa list clusters --all` answers without an error and no longer shows the cluster's ID. Until then, Red Hat still needs the roles and the OIDC provider.
5. Delete what Terraform would have deleted, each by its exact name:
   - **The eight operator roles and the OIDC provider in AWS,** with the two blocks below this list. The look must show eight roles, each with the address that you wrote down, because each cluster has an address of its own. A role with another address belongs to a newer cluster of the same name, so stop and leave it alone. The ninth line is the provider with this cluster's name. `NoSuchEntity` means that this one is gone already. If the first look shows none of the nine, you are in the wrong account, or the name or the address is wrong. The delete compares the address again, and takes the policies off each role first; they belong to AWS and stay. Do not search by the beginning of a name: for `demo`, that also finds the roles of `demo-public`. The account can have a provider for each cluster, and the forge's own. A wrong one shuts out another cluster or the pipeline.
   - **The secret,** in the cluster's Region. First `aws secretsmanager describe-secret --region "<region>" --secret-id "rosa/<name>/admin"` must show it, with the ARN that you wrote down. Another ARN means that it belongs to a newer cluster of the same name, so leave it alone. Then run `aws secretsmanager delete-secret` with the same Region, with this ARN in place of the name, and with `--force-delete-without-recovery`. This cannot be undone, and AWS reports no error if there is no such secret. So ask with `describe-secret` once more; it must answer `ResourceNotFoundException`. Without the last option, AWS keeps the secret for 30 days, and no new cluster can have this name.
   - **The OIDC configuration at Red Hat,** with `rosa delete oidc-config --oidc-config-id "<id>" --mode auto`. It first looks for the provider in AWS and says `not found`, because that one is gone already. It then says "has been removed" even if Red Hat has refused. So `rosa list oidc-config` must answer without an error, in the same Red Hat organization, and no longer show the ID. If you do not know the ID for certain, leave the configuration: it costs nothing.
6. Run the check with the cluster's ID, as above. It does not see IAM. So run the look below once more: all nine must answer `NoSuchEntity`.

The look, which only reads:

```bash
# Purpose: show the eight operator roles and the OIDC provider of one cluster.
# Common failure: the wrong AWS account, where all nine look as if they were gone already.
cluster="<name>"
address="<the address of the OIDC configuration, without https://>"
roles=()
for ending in openshift-image-registry-installer-cloud-credentials openshift-ingress-operator-cloud-credentials \
  openshift-cluster-csi-drivers-ebs-cloud-credentials openshift-cloud-network-config-controller-cloud-credentials \
  kube-system-kube-controller-manager kube-system-capa-controller-manager \
  kube-system-control-plane-operator kube-system-kms-provider; do
  roles+=("$(printf '%.64s' "$cluster-$ending")") # AWS allows 64 characters, so Terraform cuts the name there
done
provider="arn:aws:iam::$(aws sts get-caller-identity --query Account --output text):oidc-provider/$address"
trusts='Role.AssumeRolePolicyDocument.Statement[0].Principal.Federated'
for role in "${roles[@]}"; do
  aws iam get-role --role-name "$role" --query "[Role.RoleName, $trusts]" --output text
done
aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$provider" \
  --query "['the OIDC provider', Tags[?Key=='cluster'].Value | [0]]" --output text
```

Go on only when the look has answered without an error, and each role that it shows trusts the provider in the last line. If you still have the list from before the removal, compare them. The delete, in the same terminal:

```bash
# Purpose: delete the nine that the look has shown, each role only if it trusts this provider, in this account.
# Common failure: running it while Red Hat still lists the cluster, which needs them for its own removal.
# The provider goes last, and only when every role is gone.
gone() { case "$1" in *"An error occurred (NoSuchEntity) when calling the $2 operation"*) ;; *) false ;; esac; }
open=0
for role in "${roles[@]}"; do
  if ! trusted="$(aws iam get-role --role-name "$role" --query "$trusts" --output text 2>&1)"; then
    if gone "$trusted" GetRole; then echo "Gone already: $role"; else echo "No answer for $role: $trusted"; open=1; fi
    continue
  fi
  [ "$trusted" = "$provider" ] || { echo "Not deleted: $role trusts $trusted"; open=1; continue; }
  policies="$(aws iam list-attached-role-policies --role-name "$role" --query 'AttachedPolicies[].PolicyArn' --output text)" || { open=1; continue; }
  held=0
  for policy in $policies; do
    aws iam detach-role-policy --role-name "$role" --policy-arn "$policy" || held=1
  done
  if [ "$held" = 0 ] && aws iam delete-role --role-name "$role"; then echo "Deleted: $role"; else echo "Still there: $role"; open=1; fi
done
if [ "$open" != 0 ]; then
  echo "The provider stays, because a role is left. Repair what the lines above name, and run this block again."
  false
elif ! tag="$(aws iam list-open-id-connect-provider-tags --open-id-connect-provider-arn "$provider" --query "Tags[?Key=='cluster'].Value" --output text 2>&1)"; then
  if gone "$tag" ListOpenIDConnectProviderTags; then echo "Gone already: $provider"; else echo "No answer for $provider: $tag"; false; fi
elif [ "$tag" = "$cluster" ]; then
  aws iam delete-open-id-connect-provider --open-id-connect-provider-arn "$provider" && echo "Deleted: $provider"
else
  echo "Not deleted: $provider belongs to '$tag'"
  false
fi
```

## A timer for clusters with an end date

A timer removes a test cluster on its end date, also when nobody thinks of it. The example has none, because the timer must fit your environment. One way is a scheduled job outside the forge that runs the commands of ["From a terminal"](#from-a-terminal), with all their checks, its own sign-in to AWS and the secret of the deploy service account. Whatever you build, keep these rules:

- **Expect a create that was cut off.** An apply that ran out of time does not prove that there is no cluster. So make sure that no job and no command in a terminal is still working on it, and look for exactly this cluster in the state, at Red Hat and in AWS. If one of them gives no clear answer, leave the timer on and follow ["A create that was cut off"](#a-create-that-was-cut-off).
- **A removal always runs to its end,** also when the timer starts hours late. Give it the full 170 minutes. A deadline may stop a new create, never a destroy.
- **Switch off delete protection from the start** with `delete_protection = false`. Otherwise the timer cannot remove the cluster, and a timer should not have the right to switch the protection off.
- **Protect the account that starts the destroy** as strictly as the deploy role.
- **Run the timer outside the pipeline.** A newer pipeline can cancel a destroy job that waits in GitLab.
- **Let it end with the check for leftovers,** and with a line that says plainly whether something is left. A clean Terraform destroy does not know what the service has made by itself.

## A billing alarm for forgotten clusters

A mail tells you when the AWS bill reaches your limit, also in a week when nobody looks at the clusters. The alarm stops nothing by itself. An administrator applies `terraform/cost-guard/` once, with the commands in step 4 of [`README-example.md`](../../README-example.md#before-the-first-real-run). This is its core:

```hcl
# Schematic: the billing alarm, in the one region that holds billing metrics
provider "aws" {
  region = "us-east-1" # billing metrics live only here, for charges worldwide
}

resource "aws_cloudwatch_metric_alarm" "bill" {
  namespace           = "AWS/Billing"
  metric_name         = "EstimatedCharges"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = var.monthly_limit_usd # the bill so far, not a forecast
  treat_missing_data  = "breaching"           # no data is a finding, not a quiet bill
  alarm_actions       = [aws_sns_topic.bill.arn]
  # Also set: a name, the Currency dimension, statistic Maximum, a one-day period.
}
```

- **Only in `us-east-1`:** AWS has billing data in no other Region, and an alarm elsewhere never sees your bill. The folder sets this Region already.
- **Switch on the billing alerts first, in the account that pays.** An alarm there watches the whole organization. In a member account, first make sure that the data arrives.
- **Choose a limit below the amount that would hurt.** Before each apply, compare it with what the cluster will cost over its life.
- **Confirm the mail address.** You add it by hand, so that no address is in Git. Until it is confirmed, nobody hears the alarm. Then test the mail: apply the folder once with a limit below the current bill, wait until the mail arrives, and set your real limit again.
- **Do not trust a zero:** a person without the right to read the bill can see USD 0.00.

Count GitLab or GitHub separately. A GitLab server of your own and its runners cost money while they wait. On GitHub, keep enough minutes for a destroy.
