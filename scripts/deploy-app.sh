#!/bin/bash
# Deploys the app to the cluster.
# Usage: scripts/deploy-app.sh [tag]   (default: short Git commit)
# APP_ONLY=yes skips cluster-wide objects and passwords. The pipeline uses it,
# so a new cluster needs one normal run first.
# Needs AWS credentials in the environment and a kubeconfig for the cluster:
#   $(terraform -chdir=infra output -raw kubeconfig_command)
#
# Teardown: delete the ingress first, then run terraform destroy.
# Otherwise the load balancer stays behind and blocks the deletion of the VPC.
#   kubectl delete ingress tasky -n tasky
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REGION="${AWS_REGION:-us-east-1}"
KUBECTL="${KUBECTL:-kubectl}"
NAMESPACE=tasky
APP_ONLY="${APP_ONLY:-no}"
export AWS_PAGER=""

output() { terraform -chdir="$ROOT/infra" output -raw "$1"; }

secret() {
  aws ssm get-parameter --region "$REGION" --name "$1" \
    --with-decryption --query Parameter.Value --output text
}

tag="${1:-$(git -C "$ROOT" rev-parse --short=7 HEAD)}"
image="${REGISTRY_URL:-$(output registry_url)}:$tag"
cluster="${CLUSTER_NAME:-$(output cluster_name)}"

# Protects other clusters in the same kubeconfig.
case "$("$KUBECTL" config current-context)" in
  "$cluster" | *":cluster/$cluster") ;;
  *)
    echo "kubectl does not point to the cluster $cluster." >&2
    exit 1
    ;;
esac

if [ "$APP_ONLY" != yes ]; then
  "$KUBECTL" apply -f "$ROOT/k8s/namespace.yaml" -f "$ROOT/k8s/rbac.yaml" -f "$ROOT/k8s/ingress-class.yaml"

  # Passwords go through stdin, because arguments are visible to every local user.
  db_host="$(output db_private_ip)"
  db_password="$(secret /security-lab/mongodb/app)"
  session_key="$(secret /security-lab/app/session-key)"
  printf 'MONGODB_URI=mongodb://app:%s@%s:27017/go-mongodb?authSource=admin\nSECRET_KEY=%s\n' \
    "$db_password" "$db_host" "$session_key" \
    | "$KUBECTL" create secret generic tasky --namespace "$NAMESPACE" \
      --from-env-file=/dev/stdin --dry-run=client -o yaml \
    | "$KUBECTL" apply --server-side -f -
  unset db_password session_key
fi

"$KUBECTL" apply -f "$ROOT/k8s/service.yaml" -f "$ROOT/k8s/ingress.yaml"
sed "s|IMAGE_PLACEHOLDER|$image|" "$ROOT/k8s/deployment.yaml" | "$KUBECTL" apply -f -

# The first rollout also waits for a new node.
"$KUBECTL" rollout status deployment/tasky --namespace "$NAMESPACE" --timeout=10m

echo "Waiting for the load balancer"
for _ in $(seq 1 60); do
  host="$("$KUBECTL" get ingress tasky --namespace "$NAMESPACE" \
    -o 'jsonpath={.status.loadBalancer.ingress[0].hostname}')"
  if [ -n "$host" ] && curl -q -sf -m 5 -o /dev/null "http://$host/"; then
    echo "App is running: http://$host/"
    exit 0
  fi
  sleep 10
done
echo "The load balancer did not answer within 10 minutes." >&2
exit 1
