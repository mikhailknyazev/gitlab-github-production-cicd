#!/usr/bin/env bash
# Purpose: install the exact tool versions that this repository uses into one new folder,
# and refuse every download whose SHA-256 is not the value written in this file.
# Common failure: using whatever the runner image ships. The image changes every week; these lines do not.
#
#   scripts/install-tools.sh <new-folder>      then put <new-folder> first on PATH
#
# The runner must already have bash, curl, unzip, tar, make, jq 1.7 or newer and git. Change a version and
# its checksums in one commit, so that a reviewer sees both.
set -euo pipefail

dest="${1:?Usage: scripts/install-tools.sh <new-folder>}"

terraform_version=1.15.4
aws_cli_version=2.36.8
oc_version=4.22.9

# Terraform and oc checksums are the ones their publishers list beside the downloads.
# AWS publishes a signature for the CLI, not a checksum. For another version, download both files from AWS,
# check their signatures and compute the two checksums yourself.
case "$(uname -s)/$(uname -m)" in
  Linux/x86_64)
    terraform_file="terraform_${terraform_version}_linux_amd64.zip"
    terraform_sum=a71695fa6db9344db02ff1adb69cce891c1b2b4dc31c08df0dd4a12101a33b26
    aws_cli_file="awscli-exe-linux-x86_64-${aws_cli_version}.zip"
    aws_cli_sum=829a2bbad5b4821a8d006a133c34fa5ce2f362ae003ac39aa0865a6d1e1711f2
    oc_file="openshift-client-linux-${oc_version}.tar.gz"
    oc_sum=76e22160684a4313daec380437abf54a029bddc3249a824928a84379069840d1
    ;;
  Linux/aarch64)
    terraform_file="terraform_${terraform_version}_linux_arm64.zip"
    terraform_sum=87da14c6700fee1bdaffedc943c4aca7bb078aad1f3eeccbdaae0484f90e1bec
    aws_cli_file="awscli-exe-linux-aarch64-${aws_cli_version}.zip"
    aws_cli_sum=fedb42aaa0f4e9623c626008139a0e4741cfa3f7ea3067c5a479390126e09f58
    oc_file="openshift-client-linux-arm64-${oc_version}.tar.gz"
    oc_sum=c5d399d8a22f874596cdf824905dd9c8a7c724382dde310e0e1f3f124f62823b
    ;;
  *)
    echo "Stopped: no pinned tools for $(uname -s)/$(uname -m)" >&2
    exit 2
    ;;
esac

for tool in curl unzip tar sha256sum jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Stopped: $tool is not installed" >&2; exit 1; }
done
# For jq 1.6, no answer at all is a success, so a check that got none would pass. RHEL 9 and Debian 12 bring it.
if jq -e . </dev/null >/dev/null 2>&1; then
  echo "Stopped: this machine has $(jq --version), and the scripts need jq 1.7 or newer (https://jqlang.org/download/)" >&2
  exit 1
fi

# mkdir without -p fails when the folder exists: never install over a folder of unknown content.
mkdir "$dest" || { echo "Stopped: give a folder that does not exist yet, or remove $dest first" >&2; exit 1; }
dest="$(cd "$dest" && pwd)"
work="$(mktemp -d)"
# A run that stops halfway takes its own new folder away again, so that the same command can be repeated.
complete=false
trap 'rm -rf "$work"; [[ "$complete" == true ]] || rm -rf "$dest"' EXIT

# fetch <url> <sha256> <file name>
fetch() {
  curl --fail --silent --show-error --location --connect-timeout 10 --max-time 300 "$1" -o "$work/$3"
  if ! printf '%s  %s\n' "$2" "$work/$3" | sha256sum --check --status; then
    echo "Stopped: the checksum of $3 is not the pinned one" >&2
    exit 1
  fi
}

fetch "https://releases.hashicorp.com/terraform/${terraform_version}/${terraform_file}" "$terraform_sum" terraform.zip
unzip -q "$work/terraform.zip" terraform -d "$dest"

fetch "https://awscli.amazonaws.com/${aws_cli_file}" "$aws_cli_sum" aws.zip
unzip -q "$work/aws.zip" -d "$work"
"$work/aws/install" --install-dir "$dest/aws-cli" --bin-dir "$dest" >/dev/null

fetch "https://mirror.openshift.com/pub/openshift-v4/clients/ocp/${oc_version}/${oc_file}" "$oc_sum" oc.tar.gz
tar --no-same-owner -xzf "$work/oc.tar.gz" -C "$dest" oc

# Print what was installed, so that every job log names its tools.
# sed reads to the end of its input. "head -n 1" stops early, and the tool before the pipe can
# then fail the whole script.
"$dest/terraform" version | sed -n 1p
"$dest/aws" --version
"$dest/oc" version --client | sed -n 1p
complete=true
