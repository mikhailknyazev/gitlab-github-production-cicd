# The network that a cluster needs

This page helps you to prepare the network before you create a cluster: the subnets, their address ranges and the workers' way out. Take the time to choose the address ranges, because you can change them later only with a new cluster. Without a way out, the workers never become ready.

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
flowchart LR
    classDef pipe fill:#1e40af,stroke:#1e3a8a,color:#fff,rx:8,ry:8
    classDef cloud fill:#047857,stroke:#065f46,color:#fff,rx:8,ry:8
    classDef inside fill:#7c3aed,stroke:#5b21b6,color:#fff,rx:8,ry:8
    classDef plain fill:#f8fafc,stroke:#64748b,color:#1e293b,rx:8,ry:8
    subgraph VPC ["Your VPC, with its range in machine_cidr"]
        LB["Load balancer for<br/>public applications,<br/>in public subnets"]:::cloud
        W["Worker nodes with<br/>Argo CD, in one private<br/>subnet for each zone"]:::inside
        R["Runner cluster-access,<br/>in a private subnet"]:::pipe
        EP["PrivateLink endpoint,<br/>port 443, in the<br/>private subnets"]:::cloud
        NAT["NAT gateways,<br/>for example one<br/>in each zone"]:::cloud
        LB --> W
        W --> EP
        R --> EP
        W -->|"way out"| NAT
        R -->|"way out"| NAT
    end
    CP["Hosted control plane<br/>in Red Hat's account"]:::inside
    NET["Forge, registry,<br/>AWS and Red Hat:<br/>port 443"]:::plain
    EP --> CP
    NAT --> NET
```

*The simplest layout for a private cluster: the runner stands in the cluster's VPC, and `machine_cidr` covers the whole VPC. For a cluster with a public API, the runner can stand outside.*

## For every cluster

A mistake in one of these points shows only when the cluster already costs money, so tick them off before the create:

- [ ] **A VPC with DNS hostnames switched on.** Choose one other than AWS's default VPC, which has no private subnets.
- [ ] **One private subnet in each zone with workers** (three zones in the example), with the tag `kubernetes.io/role/internal-elb`. List `availability_zones` in the same order as these subnets. Choose zones that offer your worker type, because AWS does not offer each type in each zone: `aws ec2 describe-instance-type-offerings --region "<region>" --location-type availability-zone --filters "Name=instance-type,Values=m7i.xlarge" --query 'InstanceTypeOfferings[].Location' --output text`.
- [ ] **Your Terraform leaves the cluster's own tag alone.** The create puts the tag `kubernetes.io/cluster/<cluster-id>` on your subnets. If your network is in Terraform, its next plan wants to take this tag off again, because Terraform does not know it. So add this to the network's AWS provider before the create:

  ```hcl
  provider "aws" {
    region = "<region>"
    ignore_tags {
      key_prefixes = ["kubernetes.io/cluster/"]
    }
  }
  ```

- [ ] **Subnets that no other cluster uses.** Red Hat [strongly recommends](https://github.com/openshift/openshift-docs/blob/main/modules/rosa-aws-provisioned.adoc) this, and a cluster keeps its subnets for life. Leave room in the VPC's range for one more set, because a new cluster that replaces an old one runs beside it for a while.
- [ ] **For a public API or public applications, one tagged public subnet in each of these zones:** with the tag `kubernetes.io/role/elb`, in the same order of zones.
- [ ] **A way to the internet from each private subnet,** normally a NAT gateway in a public subnet of the same zone. A private cluster needs a public subnet only for this. AWS also offers a [regional NAT gateway](https://docs.aws.amazon.com/vpc/latest/userguide/nat-gateways-regional.html), which needs no public subnet and grows with the zones; try it on a test cluster first. The workers need the way out, and so does Argo CD, which runs on them and reads your Git server. If your GitLab admits only listed addresses, add the public address of each NAT gateway that the workers use, before the create. Otherwise GitLab answers Argo CD with 403, and bootstrap fails when the cluster costs money already. A NAT gateway costs by the hour and by the gigabyte. One gateway for all zones is cheaper and enough for a test cluster, but if its zone fails, no worker has a way out. Plan 5 to 8 GB for each new worker, also for each one that replaces another in an upgrade. The upgrade of the control plane pulls about 6 GB more, and each Operator adds its own images: for example, about 11 GB for OpenShift Pipelines with its first run.
- [ ] **Address ranges that do not overlap:** the machine, service and pod networks, and every network that is connected with them. Check this yourself before the create.
- [ ] **`machine_cidr` with the IPv4 range of your VPC,** in `cluster.tfvars` before the create, because it is fixed from then on. Without it, Red Hat takes its own default, and a private API then does not answer a runner outside that range (see below).

At the start of a create, Red Hat tests the way out with a machine of its own in each private subnet. It is named [`osd-network-verifier`](https://github.com/openshift/osd-network-verifier), can be as large as a worker and carries the cluster's tags. Leave these machines alone; they end by themselves within minutes.

## Also for a private API

The cluster's API can stay off the internet. Only bootstrap and verify talk to it, so only their runner needs a way into your network: on GitLab `cluster-access`, and on GitHub a machine that AWS CodeBuild starts for one job ([`github-form.md`](github-form.md)).

- [ ] **The runner's place:** in the cluster's VPC, or in a network that is connected by VPC peering, VPN or AWS Direct Connect.
- [ ] **Port 443 to the PrivateLink endpoint.** By default, the endpoint admits only addresses in `machine_cidr`. For any other address, also in the same VPC, attach one more security group to the endpoint whose tag `api.openshift.com/id` has **your cluster's ID** as its value. Other clusters' endpoints have the same tag with another value. The group admits only port 443, and only from the runner's address. It is yours, so delete it yourself when the cluster is gone. All this is possible only after the create. On a cluster without an administrator's password ([`sign_in`](sign-in-without-a-password.md)), do it within four hours, because the temporary administrator that bootstrap uses ends then. Do not change the endpoint's own group, because Red Hat does not support that ([Red Hat: additional security groups for a private cluster](https://docs.redhat.com/en/documentation/red_hat_openshift_service_on_aws/current/install-rosa_hcp_aws_private_security_groups)).
- [ ] **DNS:** Red Hat publishes the names of a private cluster in public DNS, with private addresses. Some company DNS servers drop such answers; make sure that yours does not. Before you create the cluster, test from the runner's network that it reaches the private subnets, and that its DNS server passes on answers with private addresses. Right after the create, look up the name of the cluster's API from there, and test that port 443 answers.
- [ ] **The runner's way out,** on port 443: to GitLab or GitHub, the job image registry, AWS (STS, S3, Secrets Manager), the hosts in `scripts/install-tools.sh`, and the hosts of Terraform's registry and providers. If your GitLab admits only listed addresses, add the one from which the runner comes.
- [ ] **One runner for all clusters of a repository:** they share `cluster-access` on GitLab, or one variable on GitHub. This runner can reach public clusters through its way out. For a private cluster in a second VPC, connect the two VPCs, or use a second repository if the networks must stay apart.
- [ ] **A subnet for CodeBuild, on GitHub only:** private, with a way out to GitHub, such as a NAT gateway. CodeBuild cannot use an internet gateway directly and does not support shared VPCs ([AWS: CodeBuild in a VPC](https://docs.aws.amazon.com/codebuild/latest/userguide/vpc-support.html)).
- [ ] **A way in for people,** for example [Session Manager](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager.html) to a host in the VPC. It needs no open port and no SSH key.

## If your firewall admits only listed names

With this list, your network team can open the firewall before the first job and not after each failed one. Only the cluster's own domain comes later, after each create. Open port 443 to these names; the list is from December 2026. Try the pipeline behind your firewall with a test cluster first, and watch its log for names to which one of these hosts redirects. If you make an AWS Network Firewall for that, AWS adds the role `AWSServiceRoleForNetworkFirewall` to the account. It costs nothing and stays when you delete the firewall. The firewall itself costs [about USD 0.40 an hour](https://aws.amazon.com/network-firewall/pricing/) for each endpoint in Northern Virginia, and USD 0.065 for each GB (December 2026). So remove it after the test.

| Who needs it | Names |
|---|---|
| The workers | [Red Hat's list](https://docs.redhat.com/en/documentation/red_hat_openshift_service_on_aws/current/plan-rosa_firewall_prerequisites), and your Git server for Argo CD; also `api.github.com`, if Argo CD signs in with a GitHub App. For a cluster with a public API, add the cluster's own domain with all names below it. Without it, the web console does not start and the operator `ingress` stays Degraded, so bootstrap ends red. Both recover by themselves a few minutes after you open it. You know this domain only after the create, so open it then, and again after a rebuild. It is the API's address without `api.` in front, and `rosa describe cluster` shows it. Do not allow all of `openshiftapps.com`, because other customers' clusters are below that name too |
| Your applications | The registry of each image, and the host from which it sends the image's layers. For `public.ecr.aws`, that is a name below `cloudfront.net`. If you do not want to open such names, keep the images in Amazon ECR and reach it [through VPC endpoints](https://docs.aws.amazon.com/AmazonECR/latest/userguide/vpc-endpoints.html), with the one for S3, because ECR keeps the layers there |
| The quality gate, for its checkers | `ghcr.io` and `pkg-containers.githubusercontent.com`, `github.com` and `release-assets.githubusercontent.com`, `pypi.org` and `files.pythonhosted.org`. It also needs the next two rows. If it runs on OpenShift Pipelines, the workers need all of them |
| Every job that runs Terraform | `registry.terraform.io`, `releases.hashicorp.com`, `github.com` and `release-assets.githubusercontent.com` (Red Hat's provider lies there) |
| Every job, for its tools | `awscli.amazonaws.com`, `mirror.openshift.com` and `releases.hashicorp.com` |
| Plan, apply and destroy | `api.openshift.com` and `sso.redhat.com`; in AWS `sts.<region>.amazonaws.com`, `secretsmanager.<region>.amazonaws.com`, `<state-bucket>.s3.<region>.amazonaws.com` and `iam.amazonaws.com`. Destroy also needs `ec2.<region>.amazonaws.com` and `tagging.<region>.amazonaws.com`, for its check of what is left. Leave these two open, although no earlier job uses them |
| Bootstrap and verify | the first three AWS names of the row above, and the cluster's own domain, for its API and its sign-in |
| Every runner | your GitLab and the registry of the job image; for GitHub [its own list](https://docs.github.com/en/actions/reference/runners/self-hosted-runners) |

From these jobs, your firewall's log also shows `checkpoint-api.hashicorp.com` and `api.github.com`. There Terraform and TFLint ask for newer versions of themselves. Both work without an answer, so you need not open them for that. The log can also show requests that do not come from the jobs: DNS packets to a server outside your network (UDP port 53), time servers (UDP port 123), `data.iana.org` and `oidc.op1.openshiftapps.com`. A cluster can run without them, so do not open them only because they are in the log. The names in the table are also enough for an upgrade from OpenShift 4.22 to 5.0.

### Let Red Hat test the way out before the create

A missing name then shows after three minutes, and not halfway through a create. The command starts one small machine in each subnet, asks from there for the names that Red Hat needs, and removes the machines again. Give it the cluster's private subnets and the installer role, one of [the three account-wide roles](first-setup.md#3-prepare-the-aws-account):

```bash
rosa verify network --watch --hosted-cp --region us-east-1 \
  --subnet-ids subnet-11111111111111111,subnet-22222222222222222 \
  --role-arn arn:aws:iam::123456789012:role/ManagedOpenShift-HCP-ROSA-Installer-Role
```

- **Read the words, not the exit code.** It is 0 even if a subnet failed. The line `failed Unable to verify egress to:` names the addresses that are missing. Give them to your network team, and repeat the check after the firewall has changed.
- **It also asks for `sts.amazonaws.com`,** beside the name with the Region. A cluster can come up without it. Open it too if you want a check without a fault.
- **It does not know your own names:** Argo CD's Git server, the registries of your applications, the names for the runners and the cluster's own domain. Only your first pipeline shows those.

### If the way out goes through a proxy

The cluster and the runners must each know the proxy. The example has no input for it:

- **The cluster:** add the setting `proxy` of Red Hat's provider to the cluster resource (`rhcs_cluster_rosa_hcp`) in `terraform/cluster/cluster.tf`.
- **The runners:** set the proxy for their machines. On GitLab, a job needs it too: export the variable in `before_script`, right after the guard ([why there](../reference/listings.md#what-all-five-lifecycle-jobs-share)).

## If something does not work

An error in the network often shows up far from its cause, so look here before you change the cluster:

| What you see | Where to look |
|---|---|
| Workers never become Ready | The way out of the private subnets, and in your firewall's log the names that it dropped |
| Bootstrap says `Could not resolve host` | DNS in the runner's network |
| Bootstrap runs into a timeout | The security group on the endpoint, then routes |
| Bootstrap waits for the application until its limit | Argo CD's way from the workers to your Git server, then its credential |
| A job for `cluster-access` stays pending | The runner's own way to the forge. A runner that was refused may wait up to an hour before it tries again |
