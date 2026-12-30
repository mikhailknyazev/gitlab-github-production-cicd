#!/usr/bin/env bash
# Purpose: install the four scanners of the quality gate, TFLint, Checkov, Gitleaks and actionlint, at exact
# versions into one new folder. TFLint and Gitleaks are copied out of their projects' own container
# images, each pinned by the digest of its image for this processor; every downloaded part is
# checked against its SHA-256 before it is used. Checkov comes from PyPI at an exact version.
# Common failure: "latest" scanners. A new rule version turns the gate red on a day when nothing
# changed in the repository; change a version here, in a commit that the gate tests.
#
#   scripts/install-scanners.sh <new-folder>      then put <new-folder>/bin first on PATH
#
# The runner must already have bash, curl, tar, jq, sha256sum and Python 3.10 or newer with its venv module.
set -euo pipefail

dest="${1:?Usage: scripts/install-scanners.sh <new-folder>}"

tflint_image=ghcr.io/terraform-linters/tflint # v0.66.0
gitleaks_image=ghcr.io/gitleaks/gitleaks       # v8.30.1
checkov_version=3.4.15
actionlint_version=1.7.12

# The image digest for each processor, read from each project's v0.66.0 and v8.30.1 image index.
case "$(uname -s)/$(uname -m)" in
  Linux/x86_64)
    tflint_digest=sha256:b337fcd45252da5c67ebd47c9b7cd97b5f94bf8b220aa22be061ed0b1b2d4993
    gitleaks_digest=sha256:b109bc5f8f76a38196a3e413704fc5b9e3c32360bce4e4b603bd6f45b3721dbb
    actionlint_file=actionlint_${actionlint_version}_linux_amd64.tar.gz
    actionlint_sum=sha256:8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8
    ;;
  Linux/aarch64)
    tflint_digest=sha256:1641f0c9a2eedcf16b960c95fe93db7c06ed8b3dc9601442be4d5aef68a2d440
    gitleaks_digest=sha256:6b2d52241f9d176fc59e6e3b026ea52c98f390070587d9475d6ee2bc64941815
    actionlint_file=actionlint_${actionlint_version}_linux_arm64.tar.gz
    actionlint_sum=sha256:325e971b6ba9bfa504672e29be93c24981eeb1c07576d730e9f7c8805afff0c6
    ;;
  *)
    echo "Stopped: no pinned scanners for $(uname -s)/$(uname -m)" >&2
    exit 2
    ;;
esac

for tool in curl tar jq sha256sum python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Stopped: $tool is not installed" >&2; exit 1; }
done

# With an older Python, pip says only "No matching distribution found". Read this limit again for a newer Checkov.
python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' ||
  { echo "Stopped: Checkov $checkov_version needs Python 3.10 or newer. Here is $(python3 --version)" >&2; exit 1; }

python3 -c 'import ensurepip, venv' 2>/dev/null ||
  { echo "Stopped: python3 has no venv module. On Debian and Ubuntu, install the package python3-venv" >&2; exit 1; }

# mkdir without -p fails when the folder exists: never install over a folder of unknown content.
mkdir "$dest" || { echo "Stopped: give a folder that does not exist yet, or remove $dest first" >&2; exit 1; }
dest="$(cd "$dest" && pwd)"
mkdir "$dest/bin"
work="$(mktemp -d)"
# A run that stops halfway takes its own new folder away again, so that the same command can be repeated.
complete=false
trap 'rm -rf "$work"; [[ "$complete" == true ]] || rm -rf "$dest"' EXIT

# get <url> <accept> <file>: download one part of an image from its registry. The registry's
# pull token goes in a header file, not on curl's command line, where other processes could read it.
get() {
  curl --fail --silent --show-error --location --connect-timeout 10 --max-time 300 \
    -H @"$work/auth" -H "Accept: $2" "$1" -o "$3"
}

# verified <file> <sha256:...>: the content must hash to the digest it was asked for by.
verified() {
  if ! printf '%s  %s\n' "${2#sha256:}" "$1" | sha256sum --check --status; then
    echo "Stopped: $(basename "$1") does not match its pinned digest" >&2
    exit 1
  fi
}

# from_image <registry/repository> <manifest digest> <path in the image>: copy one file into bin.
from_image() {
  local registry="${1%%/*}" repository="${1#*/}" digest="$2" path="$3" token count i media layer listing
  token="$(curl --fail --silent --show-error --connect-timeout 10 --max-time 60 \
    "https://$registry/token?scope=repository:$repository:pull" | jq -er .token)"
  (umask 077 && printf 'Authorization: Bearer %s\n' "$token" >"$work/auth")
  get "https://$registry/v2/$repository/manifests/$digest" \
    application/vnd.oci.image.manifest.v1+json "$work/manifest.json"
  verified "$work/manifest.json" "$digest"
  # The file sits in one layer; the newest layer that holds it wins, as in the image itself.
  count="$(jq -er '.layers | length' "$work/manifest.json")"
  for ((i = count - 1; i >= 0; i--)); do
    media="$(jq -er ".layers[$i].mediaType" "$work/manifest.json")"
    layer="$(jq -er ".layers[$i].digest" "$work/manifest.json")"
    case "$media" in
      *.tar+gzip | *.tar.gzip) ;;
      *) echo "Stopped: layer $layer of $1 is $media, not a gzip tar" >&2; exit 1 ;;
    esac
    get "https://$registry/v2/$repository/blobs/$layer" '*/*' "$work/layer.tar.gz"
    verified "$work/layer.tar.gz" "$layer"
    listing="$(tar -tzf "$work/layer.tar.gz")"
    if grep -qxF "$(dirname "$path")/.wh.$(basename "$path")" <<<"$listing"; then
      echo "Stopped: a newer layer of $1 removes $path" >&2
      exit 1
    fi
    if grep -qxF "$path" <<<"$listing"; then
      tar --no-same-owner -xzf "$work/layer.tar.gz" -C "$work" "$path"
      install -m 0755 "$work/$path" "$dest/bin/$(basename "$path")"
      return 0
    fi
  done
  echo "Stopped: $path is not in $1@$digest" >&2
  exit 1
}

from_image "$tflint_image" "$tflint_digest" usr/local/bin/tflint
from_image "$gitleaks_image" "$gitleaks_digest" usr/bin/gitleaks

# actionlint comes from its project's release, checked against the SHA-256 published beside it.
curl --fail --silent --show-error --location --connect-timeout 10 --max-time 300 -o "$work/actionlint.tar.gz" \
  "https://github.com/rhysd/actionlint/releases/download/v$actionlint_version/$actionlint_file"
verified "$work/actionlint.tar.gz" "$actionlint_sum"
# As root in a container without extra rights, tar cannot give a file the owner that the archive names.
tar --no-same-owner -xzf "$work/actionlint.tar.gz" -C "$dest/bin" actionlint

# Checkov is a Python program: one virtual environment of its own, at one exact version.
python3 -m venv "$dest/checkov"
# Wheels only: no source package may run its own build code here. Checkov's own dependencies
# are not pinned by hash; a lock file with hashes would pin them too.
"$dest/checkov/bin/pip" install --quiet --disable-pip-version-check --only-binary :all: \
  "checkov==$checkov_version"
ln -s "$dest/checkov/bin/checkov" "$dest/bin/checkov"

# Print what was installed, so that every job log names its scanners.
"$dest/bin/tflint" --version | sed -n 1p
echo "gitleaks $("$dest/bin/gitleaks" version)"
echo "checkov $("$dest/bin/checkov" --version)"
echo "actionlint $("$dest/bin/actionlint" --version | sed -n 1p)"
complete=true
