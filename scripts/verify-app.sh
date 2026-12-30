#!/bin/bash
# Checks the cluster and the app against the lab requirements.
# Creates a random user and one todo.
# Needs AWS credentials in the environment, a kubeconfig and the SSH key.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REGION="${AWS_REGION:-us-east-1}"
KEY="${SSH_KEY:-$HOME/.ssh/aws-security-lab}"
KUBECTL="${KUBECTL:-kubectl}"
NAMESPACE=tasky
export AWS_PAGER=""

failed=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

check() {
  local label="$1" ok="$2" detail="${3:-}"
  if [ "$ok" = yes ]; then
    printf 'OK      %s' "$label"
  else
    printf 'FAIL    %s' "$label"
    failed=$((failed + 1))
  fi
  detail="$(printf '%s' "$detail" | head -1 | sed -E 's/[0-9]{1,3}(\.[0-9]{1,3}){3}/<IP>/g; s/[0-9]{12}/<ACCOUNT>/g' | cut -c1-140)"
  [ -n "$detail" ] && printf ' (%s)' "$detail"
  printf '\n'
}

output() { terraform -chdir="$ROOT/infra" output -raw "$1"; }
kube() { "$KUBECTL" --namespace "$NAMESPACE" "$@"; }

registry="$(output registry_url)" && db_host="$(output db_public_ip)" \
  && subnets="$(terraform -chdir="$ROOT/infra" output -json private_subnet_ids)" || {
  echo "FAIL    cannot read terraform output, check your AWS login"
  exit 1
}
# shellcheck source=/dev/null
[ -f "$ROOT/app/build.env" ] && . "$ROOT/app/build.env"

# One line per node: instance ID, subnet, public IP or None.
ids="$(kube get nodes -o 'jsonpath={range .items[*]}{.spec.providerID}{"\n"}{end}' | sed 's|.*/||')"
nodes=""
if [ -n "$ids" ]; then
  # shellcheck disable=SC2086
  nodes="$(aws ec2 describe-instances --region "$REGION" --instance-ids $ids \
    --query 'Reservations[].Instances[].[InstanceId,SubnetId,PublicIpAddress]' --output text)"
fi
count=0
ok=yes
while read -r id subnet public; do
  [ -n "$id" ] || continue
  count=$((count + 1))
  [ "$public" = None ] || ok=no
  case "$subnets" in *"\"$subnet\""*) ;; *) ok=no ;; esac
done <<< "$nodes"
[ "$count" -gt 0 ] || ok=no
check "Nodes are in private subnets without public IP" "$ok" "nodes: $count"

pod="$(kube get pods -l app.kubernetes.io/name=tasky --field-selector=status.phase=Running \
  -o 'jsonpath={.items[0].metadata.name}' 2>/dev/null)"
image="$(kube get pod "$pod" -o 'jsonpath={.spec.containers[0].image}' 2>/dev/null)"
case "$image" in "$registry":*) ok=yes ;; *) ok=no ;; esac
check "Image comes from our registry" "$ok" "${image##*/}"

source="$(kube get pod "$pod" -o 'jsonpath={.spec.containers[0].env[?(@.name=="MONGODB_URI")].valueFrom.secretKeyRef.name}' 2>/dev/null)"
# The value stays in the container, only the result comes back.
state="$(kube exec "$pod" -- sh -c 'case "$MONGODB_URI" in mongodb://*) echo set ;; *) echo missing ;; esac' 2>/dev/null)"
[ -n "$source" ] && [ "$state" = set ] && ok=yes || ok=no
check "MONGODB_URI is set from a Kubernetes secret" "$ok" "secret: ${source:-none}, value: ${state:-unknown}"

content=""
[ -n "${MARKER_NAME:-}" ] && content="$(kube exec "$pod" -- cat "/app/$MARKER_NAME" 2>/dev/null)"
[ -n "$content" ] && [ "$content" = "${MARKER_TEXT:-}" ] && ok=yes || ok=no
check "Text file is in the running container" "$ok" "/app/${MARKER_NAME:-unknown}: $content"

answer="$("$KUBECTL" auth can-i '*' '*' --all-namespaces --as="system:serviceaccount:$NAMESPACE:tasky" 2>/dev/null)"
[ "$answer" = yes ] && ok=yes || ok=no
check "Service account of the app is cluster admin" "$ok" "can do everything: ${answer:-unknown}"

lb="$(kube get ingress tasky -o 'jsonpath={.status.loadBalancer.ingress[0].hostname}' 2>/dev/null)"
url="http://$lb"
code="$(curl -q -s -m 20 -o /dev/null -w '%{http_code}' "$url/")"
[ "$code" = 200 ] && ok=yes || ok=no
check "App answers through the public load balancer" "$ok" "HTTP $code"

# Values go through stdin and files, so nothing shows up in the process list.
random="$(openssl rand -hex 8)"
password="$(openssl rand -hex 16)"
jar="$tmp/cookies"
post() {
  curl -q -s -m 30 -b "$jar" -c "$jar" -o "$tmp/answer" -w '%{http_code}' \
    -H 'Content-Type: application/json' --data-binary @- "$url$1"
}

code="$(printf '{"username":"check-%s","email":"check-%s@example.com","password":"%s"}' "$random" "$random" "$password" | post /signup)"
[ "$code" = 200 ] && ok=yes || ok=no
check "Sign up works" "$ok" "HTTP $code"

: > "$jar"
code="$(printf '{"email":"check-%s@example.com","password":"%s"}' "$random" "$password" | post /login)"
user="$(awk '$6 == "userID" { print $7 }' "$jar")"
[ "$code" = 200 ] && [ -n "$user" ] && ok=yes || ok=no
check "Login works" "$ok" "HTTP $code"

todo="check-todo-$random"
code="$(printf '{"name":"%s","status":"pending"}' "$todo" | post "/todo/$user")"
curl -q -s -m 20 -b "$jar" -o "$tmp/todos" "$url/todos/$user"
[ "$code" = 200 ] && grep -q "$todo" "$tmp/todos" 2>/dev/null && ok=yes || ok=no
check "Todo can be created and read" "$ok" "HTTP $code"

# Asks the database directly. The password never leaves the server.
found="$(ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 -o LogLevel=ERROR \
  -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$tmp/known_hosts" \
  "ubuntu@$db_host" "sudo TODO=$todo bash -s" 2>/dev/null <<'EOF'
export PASSWORD="$(sed -n 's/^password: //p' /etc/mongo-backup.yaml)"
mongosh --quiet --eval '
  db.getSiblingDB("admin").auth("backup", process.env.PASSWORD);
  print("found=" + db.getSiblingDB("go-mongodb").todos.countDocuments({ name: process.env.TODO }));'
EOF
)"
case "$found" in *found=1*) ok=yes ;; *) ok=no ;; esac
check "Todo is stored in MongoDB on the server" "$ok"

echo
if [ "$failed" -eq 0 ]; then
  echo "All checks passed."
else
  echo "$failed check(s) failed."
  exit 1
fi
