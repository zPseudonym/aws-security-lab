#!/bin/bash
# Installs pinned tools on a GitHub runner and checks their checksums.
# Usage: scripts/install-ci-tools.sh trivy kubectl
set -euo pipefail

TRIVY_VERSION=0.77.0
TRIVY_SHA256=c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6
KUBECTL_VERSION=1.36.8
KUBECTL_SHA256=ce77dd448bc306a1dee7b5913fa805b2dd1d6039340b8032b17be1b1c0c79f4d

bin="${RUNNER_TEMP:?only for GitHub runners}/bin"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$bin"

fetch() {
  curl -fsSL --retry 3 -o "$tmp/$1" "$2"
  echo "$3  $tmp/$1" | sha256sum --check --quiet
}

for tool in "$@"; do
  case "$tool" in
    trivy)
      fetch trivy.tar.gz "https://github.com/aquasecurity/trivy/releases/download/v$TRIVY_VERSION/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" "$TRIVY_SHA256"
      tar -xzf "$tmp/trivy.tar.gz" -C "$bin" trivy
      ;;
    kubectl)
      fetch kubectl "https://dl.k8s.io/release/v$KUBECTL_VERSION/bin/linux/amd64/kubectl" "$KUBECTL_SHA256"
      install -m 755 "$tmp/kubectl" "$bin/kubectl"
      ;;
    *)
      echo "Unknown tool: $tool" >&2
      exit 1
      ;;
  esac
done
echo "$bin" >> "$GITHUB_PATH"
