#!/bin/bash
# Builds the app image, scans it and pushes it to ECR.
# Usage: scripts/build-image.sh [tag]   (default: short Git commit)
# BUILD_ONLY=yes stops after the scan and needs no AWS access.
# Needs Docker, Trivy and AWS credentials in the environment.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REGION="${AWS_REGION:-us-east-1}"
BUILD_ONLY="${BUILD_ONLY:-no}"
export AWS_PAGER=""

if [ ! -f "$ROOT/app/build.env" ]; then
  echo "Copy app/build.env.example to app/build.env first." >&2
  exit 1
fi
# shellcheck source=/dev/null
. "$ROOT/app/build.env"

tag="${1:-$(git -C "$ROOT" rev-parse --short=7 HEAD)}"

if [ "$BUILD_ONLY" = yes ]; then
  registry=tasky
else
  registry="${REGISTRY_URL:-$(terraform -chdir="$ROOT/infra" output -raw registry_url)}"
  # Tags are immutable, so an existing image stays as it is.
  if aws ecr describe-images --region "$REGION" --repository-name "${registry#*/}" \
    --image-ids "imageTag=$tag" >/dev/null 2>&1; then
    echo "Image with tag $tag already exists, nothing to build."
    exit 0
  fi
fi

docker buildx build --platform linux/amd64 --provenance=false --load \
  --build-arg "MARKER_NAME=${MARKER_NAME:-}" \
  --build-arg "MARKER_TEXT=${MARKER_TEXT:-}" \
  --tag "$registry:$tag" "$ROOT/app"

# Stops here if the image has serious vulnerabilities. Exceptions are listed in .trivyignore.yaml.
trivy image --skip-version-check --scanners vuln,secret --severity HIGH,CRITICAL --exit-code 1 \
  --ignorefile "$ROOT/.trivyignore.yaml" "$registry:$tag"

if [ "$BUILD_ONLY" = yes ]; then
  echo "Built and scanned image with tag $tag"
  exit 0
fi

aws ecr get-login-password --region "$REGION" \
  | docker login --username AWS --password-stdin "${registry%%/*}"
docker push --quiet "$registry:$tag" >/dev/null
echo "Pushed image with tag $tag"
