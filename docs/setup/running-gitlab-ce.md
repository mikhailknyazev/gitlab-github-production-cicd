# Running GitLab Community Edition yourself on AWS

If you run GitLab yourself, every sign-in of the pipeline to AWS depends on this server. This page shows how you set it up, protect it and move it. Practice a restore from a backup before you manage a production cluster with it.

The AWS roles trust only this GitLab's tokens. If a cluster must go while the server is down, lost or on its way to a new address, a person removes it [from a terminal](../operations/removing-a-cluster.md#from-a-terminal) with their own sign-ins to AWS and Red Hat. Only if Terraform's state is lost too, [remove it by hand](../operations/removing-a-cluster.md#if-terraforms-state-is-lost).

Everything that stays up for GitLab costs money by the hour, busy or idle. Budget about USD 260 a month at on-demand prices for the server with one runner, more than half of it for the server itself. If you do not want to run a server, compare the options in [`other-forges.md`](../design/other-forges.md).

## Make the server replaceable, and open little to the internet

If the machine breaks, you put a new one in its place and lose no data, and strangers on the internet reach only two addresses of your GitLab. For that, set the server up like this:

- **An AWS account of its own.** Whoever controls the server controls the pipeline's roles, so few people should have rights in its account. Let no cluster run there, because the people who work on a cluster often get rights in its account too. AWS advises [separate accounts for deployment tools](https://docs.aws.amazon.com/whitepapers/latest/organizing-your-aws-environment/advanced-ous.html). For a private cluster, put the runner `cluster-access` into the cluster's account, or connect the two networks ([`network-prerequisites.md`](network-prerequisites.md)).
- **A disk of its own for the data, encrypted.** GitLab's data and configuration then stay when the server is replaced.
- **Session Manager in place of SSH.** You reach the machines through AWS Systems Manager, without SSH keys and without port 22.
- **One entrance with HTTPS.** A load balancer stands in front of GitLab. Only `/.well-known/openid-configuration` and `/oauth/discovery/keys` are open to everybody, because AWS must read them (the article's Part 4). All other paths admit only listed addresses.
- **Fixed addresses for the way out.** Put the runners and their machines into private subnets behind NAT gateways with Elastic IPs, one for each zone. List these addresses twice, on the load balancer and in GitLab's own NGINX, and try Git, the API and the registry from there. A 403 from NGINX looks like a wrong runner token, so check the address lists first. Each cluster whose Argo CD reads from this GitLab needs the addresses of its NAT gateways on both lists, too. One rule of an AWS Application Load Balancer takes at most [five values](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/load-balancer-limits.html), names and addresses together, and one condition, such as the list of addresses, at most [three](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/rule-condition-types.html). Make a further rule for more.
- **NAT gateways cost money by the hour,** also when no job runs. If your pipeline runs rarely, you can remove them between runs, but no job can start until they are back. Keep their Elastic IPs. Never release one that is still in a list, because AWS can give it to another account.

**Bring it up in this order,** so that nothing is open before it is protected:

1. Mount the encrypted data disk, and check that you reach the machine through Session Manager.
2. Install the Community Edition from GitLab's Linux package, for example [on Ubuntu](https://docs.gitlab.com/install/package/ubuntu/). Give `EXTERNAL_URL` the public HTTPS address from the beginning, because AWS will trust exactly this name.
3. Set up the load balancer with its certificate and the two lists of addresses. From an address on the list, sign in and clone a small project. From any other address, only the two OIDC addresses may answer, and the sign-in page must not.
4. Compare the `issuer` in `/.well-known/openid-configuration` with the address that you will give to AWS. They must be the same, letter for letter. Then go on with [`first-setup.md`](first-setup.md).

## Protect the runners that can change your clusters

A job on these machines can hold the right to delete a cluster, so no other code may run beside it or leave files behind for it.

- **A Docker executor without special rights:** drop all capabilities. Use no privileged containers, because they have the root rights of the machine, and no shell executor, because there one job can read another project's code. Give each job of a protected runner a new virtual machine as well, so that it finds nothing of the job before.
- **Separate runners:** [two protected ones for the lifecycle jobs, and another one for the quality gate](forge-settings.md#the-runners).
- **One job at a time:** set `concurrent = 1` for each runner process, so that it never runs two jobs at the same time. [`first-setup.md`](first-setup.md) allows two, but only to try a plan on one machine. Keep the runners' tokens in AWS Secrets Manager.
- **A machine that is ready before its first job:** install Docker in the machine image, or wait for cloud-init. GitLab Runner runs `instance_ready_command` once on each new machine and ends the machine if it fails. This command waits, and then asks Docker in a new session, because the first SSH session began before the user belonged to Docker's group: `{ sudo -n timeout 600 cloud-init status --wait >/dev/null || [ $? -eq 2 ]; } && sudo -n runuser -u ec2-user -- docker info >/dev/null`. The 2 is the answer of newer versions of cloud-init when it has finished with a warning.
- **No AWS role on the machine, and none within reach.** Give the machines that run jobs no instance role. If the Docker Autoscaler starts them, its manager runs on a machine of its own, where no job runs. It needs a role that may start and end machines in the scaling groups of `lifecycle` and of `cluster-access`. If the second group is missing there, bootstrap waits for a machine while the cluster costs money. On the machines with jobs, require IMDSv2 with a hop limit of 1, and run the jobs in Docker's bridge network, never with `network_mode = "host"`. AWS says only that a hop limit of 1 *may* block containers. So the quality gate also asks in each of its jobs whether it can reach a role (Part 3). Through Docker's network, a job can also reach the services that listen on the machine. So let nothing run there that a merge request's code must not reach.
- **Enough time:** the runner's limit cuts off every longer job, and an apply can wait two hours for Red Hat. So [set the limits](forge-settings.md#the-runners) before the first lifecycle job.
- **The same version:** GitLab Runner and the GitLab server have the same major and minor version.

## If the certificate comes from your own authority

A certificate from a public authority for GitLab's address saves you this whole section. You can have one although almost all of the server is closed: a load balancer with AWS Certificate Manager needs only a DNS entry as proof. Many companies have an authority of their own, and then each program that talks to GitLab must know it:

| Who talks to GitLab | What it needs |
|---|---|
| Each runner, and the checkout in its jobs | `tls-ca-file = "<path>"` in the runner's configuration. If a job of your own calls Git once more in a script, write `GIT_SSL_CAINFO="$CI_SERVER_TLS_CA_FILE"` before that command |
| `plan` and `apply`, when they ask for the newest commit | nothing more: they take the file from the runner |
| Docker on the runners' machines, if the job image is in GitLab's registry | the authority's certificate as `/etc/docker/certs.d/<registry-host>/ca.crt`, with `:<port>` behind the host if the registry has a port of its own |
| Argo CD in each cluster | the authority's certificate as the reviewed file `bootstrap/git-server-ca.pem`; bootstrap hands it to Argo CD |
| AWS, for the pipeline's roles | the thumbprint of the authority in the IAM identity provider. IAM fetches it when the provider is created. Before the authority changes, name the old one and the new one: `aws iam update-open-id-connect-provider-thumbprint --open-id-connect-provider-arn "<arn>" --thumbprint-list "<old>" "<new>"` replaces the whole list |
| Red Hat's service, for a cluster without a password | the certificate in `issuer_ca` of [`sign_in`](sign-in-without-a-password.md#set-it-up) |
| Pipelines as Code, if you use it | [its own guide](../design/argo-cd-and-tekton.md#try-the-quality-gate-on-tekton) |
| Each machine from which a person works | the authority in the operating system's own list, because the scripts ignore Git's personal settings; for Docker, the file named above |

**When this certificate changes,** first put the new one into each of these places. The runner's `tls-ca-file` can hold the old and the new one together, so add the new one before the day of the change. Then look for pipelines that bring a certificate file of their own, for example with `GIT_SSL_CAINFO` or `SSL_CERT_FILE`: a job uses that file instead of the runner's. If GitLab's new certificate cannot be verified with it, the checkout fails although the runner is in order. At the end, run one small job on every runner, because a runner that is shown as online says nothing about the checkout.

Before you rely on it, try the sign-in to AWS with a plan, and the sign-in to a cluster with a test cluster ([what else to try first](../design/demonstrated.md#try-these-first-in-your-own-environment)).

The certificate of an authority is no secret, so it may stand in Git. Its private key stays with the authority. Whoever has that key can pretend to be your GitLab, and for AWS that means the pipeline's roles.

## Back up the secrets file, and test the restore

GitLab's own backup alone does not bring everything back. `gitlab-backup create` leaves out `/etc/gitlab`, with `gitlab-secrets.json` in it, and everything in object storage. With the keys in `gitlab-secrets.json`, GitLab decrypts what it stores encrypted in the database: the key that signs the job tokens, CI/CD variables, runner tokens and the users' second factors. So keep the file that belongs to each backup. Without it, your projects and old pipelines come back after a restore, but GitLab cannot read these parts. The address with the public signing keys then answers with an error, so no job can sign in to AWS.

- **Back up both every night:** `sudo gitlab-backup create` makes GitLab's archive, and `sudo gitlab-ctl backup-etc` one of `/etc/gitlab`, with `gitlab-secrets.json` in it. Copy both, with SHA-256 checksums, into an encrypted S3 bucket that keeps old versions. Raise an alarm if the newest backup is older than 24 hours.
- **Guard both files like a key to AWS.** The key that signs the job tokens is in the database. Whoever has both files could make tokens that AWS trusts.
- **Think of object storage.** If your registry's images are there, back them up too, or write down how to build them again.

### Test the restore in a network without a way out

Only a restore shows that the backup is complete. But a restored GitLab with the same name could also make valid tokens for AWS, and it could send mail or call webhooks as if it were the real one. So restore it on a separate machine in a closed network, which has no way out and which nothing from outside can reach, except the person who does the test. Switch off mail, webhooks, the production runners and the registry there.

Install exactly the same version and edition of GitLab on this machine, without any data. First put the backup's `gitlab-secrets.json` into `/etc/gitlab` and run `sudo gitlab-ctl reconfigure`. Then put the archive into GitLab's backup folder and give it to the user `git`. Stop Puma and Sidekiq, the two services that use the database, and load the archive with `gitlab-backup restore`. Before you start GitLab again, let the database count its tables anew with `ANALYZE VERBOSE;`, or GitLab can be slow and show wrong numbers. [GitLab's instructions](https://docs.gitlab.com/administration/backup_restore/restore_gitlab/) have the exact commands.

When the sign-in page answers again, check in this order whether everything has come back:

1. Run GitLab's own checks: `sudo gitlab-rake gitlab:check SANITIZE=true`, and `sudo gitlab-rake gitlab:doctor:secrets`, which tries to decrypt the stored secrets. Read the total at the end of its output: it must say 0 affected rows. The command itself ends without an error even if GitLab cannot read some secrets.
2. Sign in, and look at a project, a commit, a pipeline and a protected branch that you know.
3. Compare the issuer in `/.well-known/openid-configuration` and the public keys at `/oauth/discovery/keys` with those that the real server had at the time of the backup. They must be the same, because AWS accepts only tokens with this issuer that are signed with these keys.
4. Run one test job on a runner that you use only for this trial, inside the closed network. Check the signature of its token against those keys, and read its subject and audience. Do not let the job print the token.

Allow an hour and a few dollars for the trial. Afterwards delete the copy with its disks and snapshots, because it holds the signing key and costs money by the hour.

## Upgrade through the required stops

If you skip a required version, the upgrade can fail, and without GitLab the pipeline can neither change nor remove a cluster. GitLab names versions at which every upgrade must stop, because a later version expects data that was converted there. For 19.x, they are 19.2, 19.5, 19.8 and 19.11; the last two are not out yet (December 2026). If you come from an older 18.x, 18.11 is a stop too. Allow about 30 minutes for each stop:

1. Back up GitLab and `/etc/gitlab`, pause the runners, let the running jobs end, and close the entrance.
2. Stop GitLab and the EC2 instance, and take a snapshot of both EBS volumes.
3. Start the machine again, with the entrance still closed. Install the newest patch of this one stop, and wait until its [background migrations](https://docs.gitlab.com/update/background_migrations/) are done. GitLab's web page can answer before its database is ready, so also ask [its readiness check](https://docs.gitlab.com/administration/monitoring/health_check/) with `?all=1` on the server itself.
4. Run GitLab's own checks. Look at a commit, an artifact and a registry image that you know, and at the two public OIDC addresses. Then open the entrance again.

An apply that waits for a person is still there after the upgrade, and the runners go on with their old version until the last stop. Upgrade the runners after the server. Delete the snapshots when you no longer want to go back.

### Install critical security patches within days

Your GitLab signs the tokens with which the jobs sign in to AWS, so a security hole in the server can also open the way to your clusters. Ask one person in your team to follow [GitLab's list of patch releases](https://docs.gitlab.com/releases/patches/) or its [RSS feed](https://docs.gitlab.com/releases/patch-releases.xml), where the critical ones are marked. A patch stays within the same minor version, for example from 19.6.3 to 19.6.4, so it needs the four steps above only once.

## Resize after measuring

A smaller server saves money only if it still carries the load. So measure CPU and memory for at least two weeks first. Pin the EC2 image (AMI) before you plan a new size with Terraform. Otherwise a newer image can replace the server.

## Move GitLab to a new address

With this order, no job runs into a refused sign-in: work rests until AWS trusts the new address too. AWS trusts the issuer's address, and by default that is the address of the server. So a new address needs a second identity provider and a second trust statement for a while, unless your job tokens already have an issuer address of their own (see the end of this section).

Allow most of a day. First list all webhooks, mirrors and other systems that use the old address. Let people with a security key (WebAuthn) set up an authenticator app, because the key works only with the old address.

1. Create the new DNS entries and a certificate for both names. Pause new work, and let the running jobs end.
2. Send both names to the server, with a certificate that covers them for GitLab and for its registry. Try from a runner, and from a container like that of a job, that the new name is found and its certificate is trusted. Then change `external_url` and `registry_external_url` on the server, `url` on each runner, and `project_url` in the pipeline file, which the guard of Part 2 checks. From then on, GitLab names only the new addresses to its jobs, although the old ones still answer.
3. Add the second identity provider, and a second trust statement to each role, outside `terraform/pipeline-trust/` (Part 4). Until step 5, do not apply that root, because it would take the second statement out again.
4. Check that a job can sign in with the new issuer, that a project without trust is refused, and that the runners reach Git, the API and the registry. Then open the entrance.
5. When the logs show no use of the old name any more, remove the old trust statements and names. Remove the old identity provider only when no role's trust policy refers to it any more. Then bring Terraform in line: the new provider exists already, so give its ARN as `oidc_provider_arn`, and first take the old one out of the state ([`several-accounts.md`](several-accounts.md#3-prepare-the-account)). A plan must then show no changes. Tell the developers to change their Git remotes.

**Clusters without a password** ([`sign_in`](sign-in-without-a-password.md#later-changes-a-new-project-path-address-or-sign-in-value)) trust only one issuer at a time. Between the change of the address and the next apply and bootstrap, nobody can sign in to them with a token. Shortly before the change, take a temporary administrator for each of them, with enough hours in `--expiration` to last until its next bootstrap. Then move them one by one right after step 3, because the pipeline that moves them signs in to AWS with the new address itself.

You do not have to enter a thumbprint for the new identity provider. If you leave it out, IAM fetches the one of the certificate authority when you create the provider. AWS uses it only in these cases: the certificate was not signed by a trusted CA, AWS cannot fetch it, or the server insists on TLS 1.3.

### Avoid this with an issuer address of its own

If the job tokens have an issuer address of their own, GitLab can move without a change at AWS. Set it before you create the first trust policy: `ci_id_tokens_issuer_url` (since GitLab 18.1; Part 7). It pays if you expect a move; otherwise, the server's own address is less work. Try it on a test server first.

- In `terraform/pipeline-trust/`, name the host of this address, not the server's.
- You publish the discovery document and a copy of the signing keys at this address yourself, for example in S3. GitLab's own document still names the server. So write the new address into `issuer`, and the address of your copy of the keys into `jwks_uri`, or every sign-in is refused. Upload the keys again whenever GitLab's signing key changes, or no job can sign in.
- Protect the bucket well: whoever can write to it can sign in to every AWS account that trusts it.
- It changes only the tokens of jobs, not those of people. So do not use it where people sign in to a cluster through GitLab.

## See also

These pages have the exact commands for your version of GitLab:

- [GitLab: back up GitLab](https://docs.gitlab.com/administration/backup_restore/backup_gitlab/)
- [GitLab: upgrade paths and required upgrade stops](https://docs.gitlab.com/update/upgrade_paths/)
- [GitLab: security for self-managed runners](https://docs.gitlab.com/runner/security/)
- [GitLab: configure a non-public GitLab instance for AWS](https://docs.gitlab.com/ci/cloud_services/aws/#configure-a-non-public-gitlab-instance)
