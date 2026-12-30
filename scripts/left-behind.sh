#!/usr/bin/env bash
# Purpose: ask AWS, not Terraform, what is still left of one cluster. It reads and changes
# nothing, so it is safe to run at any time: after a destroy, or weeks later from a terminal.
#
#   scripts/left-behind.sh <cluster-name> <region> [<cluster-id>]
#
# Two tags are read. "cluster" is the tag that this repository puts on everything it creates.
# "api.openshift.com/id" is the tag that the service puts on what it creates in your network,
# such as the PrivateLink endpoint of the control plane and its security groups, and on the volumes and snapshots
# of your applications. Those were never in Terraform's state.
# What carries neither tag is not found, for example a snapshot that a backup service has made.
# AWS's tag list keeps the names of deleted resources for a long time. So each name on it is read once more in
# its own service, and only what still exists there counts as left behind.
# Common failure: a check that prints "nothing found" when its question could not be asked.
# Here a read that fails stops the script. Unknown is never reported as empty.
set +x
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "Usage: scripts/left-behind.sh <cluster-name> <region> [<cluster-id>]" >&2
  exit 2
fi
cluster="$1" region="$2" cluster_id="${3:-}"
if [[ ! "$cluster" =~ ^[a-z][-a-z0-9]{1,18}[a-z0-9]$ ]]; then
  echo "Stopped: '$cluster' is not a valid cluster name" >&2
  exit 2
fi
if [[ ! "$region" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]+$ ]]; then
  echo "Stopped: '$region' is not an AWS region" >&2
  exit 2
fi
if [[ -n "$cluster_id" && ! "$cluster_id" =~ ^[a-z0-9]{8,64}$ ]]; then
  echo "Stopped: '$cluster_id' is not a valid cluster ID" >&2
  exit 2
fi
for tool in aws jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Stopped: $tool is not installed" >&2; exit 1; }
done

# tagged <key> <value>: the names of everything in this region that carries the tag.
tagged() {
  local answer
  if ! answer="$(aws resourcegroupstaggingapi get-resources --region "$region" \
    --tag-filters "Key=$1,Values=$2" --output json --no-cli-pager)"; then
    echo "Stopped: AWS could not be asked what carries the tag $1=$2. That is not 'nothing found'." >&2
    return 1
  fi
  # The AWS CLI follows the pages by itself. A token in the answer means that it did not finish.
  jq -ser '
    if length == 1 and (.[0].ResourceTagMappingList | type == "array") and
      (.[0].PaginationToken // "") == "" and
      all(.[0].ResourceTagMappingList[]; (.ResourceARN | type == "string" and length > 0))
    then .[0].ResourceTagMappingList | map(.ResourceARN) | join("\n")
    else error("AWS did not return one complete resource list") end' <<<"$answer" || {
    echo "Stopped: AWS did not return a complete list for $1=$2" >&2
    return 1
  }
}

# still_there <name>: asks the resource's own service. Only a clear "not found", an empty list, or a state that means
# the end takes a name off the list. AWS answers with an empty list for a machine that ended some time ago.
# A type that this script does not know stays on the list, for a person to read.
errors="$(mktemp)"
trap 'rm -f "$errors"' EXIT
still_there() {
  local name="$1" id="${1##*/}" states
  case "$name" in
    arn:*:ec2:*:instance/*) set -- describe-instances --instance-ids "$id" --query 'Reservations[].Instances[].State.Name' ;;
    arn:*:ec2:*:volume/*) set -- describe-volumes --volume-ids "$id" --query 'Volumes[].State' ;;
    arn:*:ec2:*:snapshot/*) set -- describe-snapshots --snapshot-ids "$id" --query 'Snapshots[].State' ;;
    arn:*:ec2:*:network-interface/*) set -- describe-network-interfaces --network-interface-ids "$id" --query 'NetworkInterfaces[].Status' ;;
    arn:*:ec2:*:security-group/*) set -- describe-security-groups --group-ids "$id" --query 'SecurityGroups[].GroupId' ;;
    arn:*:ec2:*:vpc-endpoint/*) set -- describe-vpc-endpoints --vpc-endpoint-ids "$id" --query 'VpcEndpoints[].State' ;;
    *) return 0 ;;
  esac
  if ! states="$(aws ec2 "$@" --region "$region" --output json --no-cli-pager 2>"$errors")"; then
    grep -Eq '\(Invalid[A-Za-z]+\.NotFound\)' "$errors" && return 1
    echo "Stopped: AWS could not be asked whether $name still exists. That is not 'gone'." >&2
    sed 's/^/  /' "$errors" >&2
    exit 1
  fi
  if ! states="$(jq -ser 'if length == 1 and (.[0] | type == "array" and all(.[]; type == "string" and length > 0))
    then .[0] | join(" ") else error("AWS did not return a list") end' <<<"$states")"; then
    echo "Stopped: AWS did not report the state of $name. That is not 'gone'." >&2
    exit 1
  fi
  [[ -n "$states" && ! "$states" =~ ^(terminated|[Dd]eleted)$ ]]
}

# group_steps: for each security group on the list, what a person does next. Nothing is run here.
# The service can remove its endpoint and leave the endpoint's group behind. The name tag proves
# nothing, because another cluster could carry the same name. So a command is printed only for a group whose own
# tag in EC2 holds the ID of this cluster. Any other answer, or none, prints no command.
group_steps() {
  local name id network
  while IFS= read -r name; do
    id="${name##*/}" network=""
    [[ "$name" == arn:*:ec2:*:security-group/* && "$id" =~ ^sg-[a-z0-9]+$ ]] || continue
    if [[ -n "$cluster_id" ]]; then
      network="$(aws ec2 describe-security-groups --group-ids "$id" --region "$region" --output text --no-cli-pager \
        --query "SecurityGroups[?Tags[?Key=='api.openshift.com/id' && Value=='$cluster_id']].VpcId" 2>/dev/null)" || network=""
    fi
    if [[ ! "$network" =~ ^vpc-[a-z0-9]+$ ]]; then
      cat <<EOF

The security group $id does not carry the tag api.openshift.com/id=${cluster_id:-<cluster-id>}, or EC2 did not say so.
Read who made it and what uses it before you change it.
EOF
      continue
    fi
    cat <<EOF

The service made the security group $id in the network $network. What uses it, and which groups name it in a rule?
  aws ec2 describe-network-interfaces --region $region --filters Name=group-id,Values=$id --query 'NetworkInterfaces[].NetworkInterfaceId'
  aws ec2 describe-security-groups --region $region --query "SecurityGroups[?contains(to_string([IpPermissions, IpPermissionsEgress]), '$id')].GroupId"
Another network can use it too: one that is connected to this one, or one that the group was shared with.
  aws ec2 describe-security-group-references --region $region --group-id $id --query 'SecurityGroupReferenceSet[].ReferencingVpcId'
  aws ec2 describe-security-group-vpc-associations --region $region --filters Name=group-id,Values=$id --query 'SecurityGroupVpcAssociations[].VpcId'
Only in the account and network of your cluster, when the second list holds no other group and the other three are
empty, remove this one group. An error is not an empty list:
  aws ec2 delete-security-group --region $region --group-id $id
EOF
  done
}

# data_first: volumes and snapshots on the list can be the last copy of somebody's data, so they are named once more.
data_first() {
  local kept
  kept="$(sed -nE 's#^arn:[^:]*:ec2:[^:]*:[^:]*:(volume|snapshot)/#  \1 #p')"
  [[ -z "$kept" ]] || cat <<EOT

These can hold the data of your applications, and nobody can undo their delete. Keep them until the data is restored
and tested, or until its owner gives it up:
$kept
EOT
}

# The tag read answers for one region: the cluster's, given above. IAM is a global service,
# so the operator roles and the OIDC provider are proven by Terraform's empty state, not here.
limit="${ABSENCE_WAIT_SECONDS:-600}"
step="${WAIT_STEP_SECONDS:-30}"
# Both are used in arithmetic, where bash would evaluate any text it is given as an expression.
if [[ ! "$limit" =~ ^[0-9]{1,5}$ || ! "$step" =~ ^[0-9]{1,4}$ ]]; then
  echo "Stopped: ABSENCE_WAIT_SECONDS and WAIT_STEP_SECONDS must be whole numbers of seconds" >&2
  exit 2
fi
started=$SECONDS
stale="" told=""
while true; do
  left="$(tagged cluster "$cluster")"
  by_id=""
  if [[ -n "$cluster_id" ]]; then
    by_id="$(tagged api.openshift.com/id "$cluster_id")"
    left+="${left:+$'\n'}$by_id"
  fi
  listed="$(sort -u <<<"$left" | sed '/^$/d')" left=""
  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    grep -Fxq -- "$name" <<<"$stale" && continue
    if still_there "$name"; then left+="$name"$'\n'; else stale+="$name"$'\n'; fi
  done <<<"$listed"
  [[ -z "$left" ]] && break
  if ((SECONDS - started >= limit)); then
    # Two lists, because the name alone does not say which cluster: one that was built again has the same.
    sure="$(grep -Fx -- "$by_id" <<<"$left" | sed '/^$/d')" || sure=""
    name_only="$(grep -Fxv -- "$by_id" <<<"$left" | sed '/^$/d')" || name_only=""
    echo "AWS still has these resources for $cluster:" >&2
    sed '/^$/d; s/^/  /' <<<"$sure" >&2
    if [[ -n "$name_only" ]]; then
      echo "These carry the name $cluster${cluster_id:+, but not the ID $cluster_id}. If a new cluster of this name stands or is" >&2
      echo "being made, they may be its own. Make sure that there is none before you remove one of them:" >&2
      sed '/^$/d; s/^/  /' <<<"$name_only" >&2
    fi
    echo "Stopped: a person reads each one in its own service and removes it there. What the service made" >&2
    echo "in your network is not in Terraform's state, and what still exists can still be billed." >&2
    data_first <<<"$left" >&2
    group_steps <<<"$left" >&2
    exit 1
  fi
  [[ -n "$told" ]] || echo "Still in AWS for $cluster: $(sed '/^$/d' <<<"$left" | wc -l | tr -d ' '). Some resources go by themselves, so this check looks again for up to $limit seconds."
  told=yes
  sleep "$step"
done

listed="AWS lists nothing"
if [[ -n "$stale" ]]; then
  echo "AWS's tag list still shows $(sed '/^$/d' <<<"$stale" | wc -l | tr -d ' ') names, and each is gone in its own service."
  listed="Nothing else is listed"
fi
if [[ -n "$cluster_id" ]]; then
  echo "$listed with the tag cluster=$cluster or api.openshift.com/id=$cluster_id in $region."
else
  echo "$listed with the tag cluster=$cluster in $region. No cluster ID was given,"
  echo "so what the service itself created was not asked for."
fi
