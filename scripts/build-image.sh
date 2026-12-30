#!/bin/bash
# Builds the app image and pushes it to ECR.
# Usage: scripts/build-image.sh [tag]   (default: short Git commit)
# Needs Docker and AWS credentials in the environment.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REGION="${AWS_REGION:-us-east-1}"
export AWS_PAGER=""

if [ ! -f "$ROOT/app/build.env" ]; then
  echo "Copy app/build.env.example to app/build.env first." >&2
  exit 1
fi
# shellcheck source=/dev/null
. "$ROOT/app/build.env"

tag="${1:-$(git -C "$ROOT" rev-parse --short HEAD)}"
registry="$(terraform -chdir="$ROOT/infra" output -raw registry_url)"

# Tags are immutable, so an existing image stays as it is.
if aws ecr describe-images --region "$REGION" --repository-name "${registry#*/}" \
  --image-ids "imageTag=$tag" >/dev/null 2>&1; then
  echo "Image with tag $tag already exists, nothing to build."
  exit 0
fi

aws ecr get-login-password --region "$REGION" \
  | docker login --username AWS --password-stdin "${registry%%/*}"

docker buildx build --platform linux/amd64 --provenance=false \
  --build-arg "MARKER_NAME=${MARKER_NAME:-}" \
  --build-arg "MARKER_TEXT=${MARKER_TEXT:-}" \
  --tag "$registry:$tag" --push "$ROOT/app"

echo "Pushed image with tag $tag"
