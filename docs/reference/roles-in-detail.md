# The pipeline's roles in detail

This page shows your security team what each of the pipeline's three AWS roles may do, and for which clusters. If a job needs one more right, you find here which role to extend.

## What each role may do

In the table below, you see which role could read a secret, change a cluster or delete one. An administrator creates the three roles together, as one *set of roles*, with the Terraform folder `terraform/pipeline-trust/`. They have far fewer rights than Red Hat's installer role, with which Red Hat builds the cluster in your account. They change something, or read a state or a secret, only for the clusters in a list that the administrator keeps there (`cluster_names`). A few reads reach further:

- the names of the objects in the state bucket;
- details of identity providers and of Red Hat's account roles (plan and deploy);
- the search for tags in the Region, and the EC2 reads for instances, network interfaces, security groups, volumes, snapshots and VPC endpoints (deploy);
- the Red Hat secrets and Argo CD's secret, which all clusters share.

| What | plan role | deploy role | access role |
|---|---|---|---|
| Terraform's state of the listed clusters | reads | reads and writes | reads |
| The lock beside it | takes and gives back | takes and gives back | - |
| Saved plans | writes, cannot read | reads and deletes | - |
| Red Hat service account for plan | reads | - | - |
| Red Hat service account for apply and destroy | - | reads | - |
| The cluster administrator's password, if the cluster has one | reads | creates, reads, deletes | reads |
| Argo CD's access to Git | - | - | reads |
| Operator roles and identity providers of the clusters | reads | creates, changes, deletes | - |
| What still carries a cluster's tag after a destroy | - | lists | - |
| The pipeline's roles themselves and the GitLab or GitHub identity provider | cannot change | cannot change | cannot change |

The deploy role manages the eight operator roles by their exact names, and the clusters' identity providers by their tag.

A `Deny` in every role stops it from changing the pipeline's own roles and the forge's identity provider.

## What to keep when you change a role

If you loosen one of these limits, a job can reach clusters or policies that are not on your list:

- **Exact cluster names, no wildcard.** `demo-*` also matches `demo-eu`.
- **Exactly Red Hat's eight operator policies.** With `ROSA*`, somebody could attach the installer's policy, or the ninth operator policy of AWS (for the Karpenter controller), which this design leaves out.
- **Subject and audience together.** Every project on your GitLab server, and every repository on GitHub, can ask for a token with any audience. A trust policy that checks only the audience would let any of them take the role. So check both, each with its full text and without a wildcard.
- **The conditions on the tag `cluster` for identity providers.** Nobody knows the address of a cluster's provider before the create, so the tag has to protect it:
  - The deploy role may create a provider only at Red Hat's address and with the `cluster` tag of a listed cluster (`aws:RequestTag`). It may change or delete only a provider that has such a tag already (`aws:ResourceTag`).
  - `Deny` statements stop it from removing the tag `cluster`, giving it a value that is not in the list, or changing the tag of a provider that belongs to a cluster outside the list. So a tag on the providers of your other clusters protects them.
  - The deploy role can still change the tag from one listed name to another, and it can change the other tags of a provider with a listed name.
  - **Keep other clusters in another account, or tag their providers.** Otherwise a gap remains: with `TagOpenIDConnectProvider`, the role can give a listed name to a Red Hat provider that has no tag `cluster` at all.

## Limits to plan for

These limits tell you whom you have to trust, and when you need a second set of roles:

- **The deploy role is as strong as the eight operator policies together.** It writes the trust policies of the operator roles, and no condition in IAM can look into a trust policy. So whoever controls this role can use every right in those policies, within their own conditions on resources and tags. One of them can start and end EC2 instances with the tag `red-hat-managed`.
- **AWS sees where a job runs, not whether its code was reviewed.** On GitLab, the roles trust the protected `main`; on GitHub, named workflow files on `main`. Whether somebody has read the code is a matter of the branch rules. If you loosen them, code that nobody has read can use these roles.
- **The plan role reads secrets.** It changes no cluster, but it reads the state, which holds the administrator's password of each cluster that has one, and its own Red Hat credential.
- **The plan role can overwrite `commit.txt`,** the file beside a saved plan that names the plan's commit. The SHA-256 checksum stops an apply if somebody has exchanged the plan, but it does not cover this file. Apply only compares the commit in it with the commit of its own run. If you want S3 to refuse the overwriting, two changes belong together: the upload in `scripts/plan.sh` must be a [conditional write](https://docs.aws.amazon.com/AmazonS3/latest/userguide/conditional-writes-enforce.html), and the bucket policy must insist on it.
- **Four clusters for each set of roles.** IAM allows 10,240 characters for all inline policies of one role together. With four clusters, the deploy role needs most of them, because it names each cluster and each of its eight operator roles in full, so that a job cannot touch the roles, the state or the secret of another cluster. So Terraform refuses a fifth name in the list, and with long names even four can be too many. It measures the policies before it creates or changes the role.
- **The fifth cluster needs a second set of roles,** with a name, a list of clusters and a Terraform state of its own ([the steps](../setup/several-accounts.md)).

## When a run stops with `AccessDenied`

You can repair such a run without opening the way to other clusters. First check the conditions on the tag `cluster`, above all where the identity provider is created: that is the statement `CreateClusterIdentityProviders` in `terraform/pipeline-trust/roles.tf`. Then add the one right that is missing, and only for the listed clusters. Never add `*` or an administrator policy "until it works". An apply makes calls that the plan did not make, so a green plan does not prove that the role is complete.

Agree in advance how a role may grow. This example has a rule of its own, which is not a recommendation of AWS:

- Rights to read are given in groups, by the beginning of their names, such as `Describe*` and `List*`, and `Get*` only where it returns configuration.
- Each right to change something is given by its full name.
- Rights to read the value of a secret name the secret, and are never given for all secrets.

Try the pipeline's whole work on a test cluster: create, change, upgrade and destroy. Then compare the role with the calls in AWS CloudTrail (the article's Part 4). A right that no job has used is a candidate for removal. Ask first what it is for, because a repair after a failed run can need it, and test the smaller role again. Keep the rights that CloudTrail does not show: calls for S3 objects, unless you record data events, and the `Tag*` rights, which a create with tags needs.
