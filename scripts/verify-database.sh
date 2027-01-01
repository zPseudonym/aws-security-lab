#!/bin/bash
# Checks the database server and its backups against the lab requirements.
# Needs AWS credentials in the environment and the SSH key.
set -uo pipefail

REGION="${AWS_REGION:-us-east-1}"
KEY="${SSH_KEY:-$HOME/.ssh/aws-security-lab}"
ROLE=aws-security-lab-db
INFRA="$(cd "$(dirname "$0")/../infra" && pwd)"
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

output() { terraform -chdir="$INFRA" output -raw "$1"; }
host="$(output db_public_ip)" && bucket="$(output backup_bucket)" || {
  echo "FAIL    cannot read terraform output, check your AWS login"
  exit 1
}

# The server key changes with every rebuild, so it is only kept for this run.
remote() {
  ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 -o LogLevel=ERROR \
    -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$tmp/known_hosts" \
    "ubuntu@$host" "$1" 2>&1 </dev/null
}

if nc -z -w 5 "$host" 22 >/dev/null 2>&1; then ok=yes; else ok=no; fi
check "SSH is reachable from the internet" "$ok"

version="$(remote '. /etc/os-release && echo "$VERSION_ID"')"
[ "$version" = 20.04 ] && ok=yes || ok=no
check "Operating system is Ubuntu 20.04" "$ok" "$version"

age="$(remote 'built=$(sed -n "s/^serial: *\([0-9]\{8\}\).*/\1/p" /etc/cloud/build.info); [ -n "$built" ] && echo $((($(date +%s) - $(date -d "$built" +%s)) / 86400))')"
case "$age" in
  '' | *[!0-9]*) ok=no ;;
  *) [ "$age" -gt 365 ] && ok=yes || ok=no ;;
esac
check "Image is more than one year old" "$ok" "age in days: $age"

decision="$(role_arn="$(aws iam get-role --role-name "$ROLE" --query Role.Arn --output text 2>&1)" \
  && aws iam simulate-principal-policy --policy-source-arn "$role_arn" --action-names ec2:RunInstances \
    --context-entries "ContextKeyName=aws:RequestedRegion,ContextKeyValues=$REGION,ContextKeyType=string" \
      "ContextKeyName=ec2:InstanceType,ContextKeyValues=t3.micro,ContextKeyType=string" \
    --query 'EvaluationResults[0].EvalDecision' --output text --region "$REGION" 2>&1)"
[ "$decision" = allowed ] && ok=yes || ok=no
check "Server role can create new EC2 instances" "$ok" "${decision:-cannot read role}"

mongod="$(remote 'mongod --version | sed -n "s/^db version v//p"')"
[ "$mongod" = 6.0.20 ] && ok=yes || ok=no
check "MongoDB version is 6.0.20" "$ok" "$mongod"

answer="$(remote "mongosh --quiet --eval 'db.getSiblingDB(\"go-mongodb\").getCollectionNames()'")"
case "$answer" in *"requires authentication"*) ok=yes ;; *) ok=no ;; esac
check "MongoDB requires authentication" "$ok" "$answer"

# A closed port proves nothing unless MongoDB listens on all interfaces.
listening="$(remote 'ss -Hltn "sport = :27017"')"
case "$listening" in *0.0.0.0:27017*) ok=yes ;; *) ok=no ;; esac
if [ "$ok" = yes ] && nc -z -w 5 "$host" 27017 >/dev/null 2>&1; then ok=no; fi
check "MongoDB is running and port 27017 is closed to the internet" "$ok"

timer="$(remote 'systemctl is-active mongo-backup.timer')"
[ "$timer" = active ] && ok=yes || ok=no
check "Daily backup timer is active" "$ok" "$timer"

# curl sends no AWS credentials, so this is what a stranger sees.
url="https://$bucket.s3.$REGION.amazonaws.com"
code="$(curl -q -s -m 20 -o "$tmp/list.xml" -w '%{http_code}' "$url/?list-type=2")"
latest="$(tr '<' '\n' < "$tmp/list.xml" 2>/dev/null | sed -n 's/^Key>//p' | sort | tail -1)"
[ "$code" = 200 ] && [ -n "$latest" ] && ok=yes || ok=no
check "Backups can be listed without credentials" "$ok" "HTTP $code, latest: ${latest:-none}"

ok=no
if [ -n "$latest" ] && curl -q -sf -m 60 -o "$tmp/backup.gz" "$url/$latest" && gzip -t "$tmp/backup.gz" 2>/dev/null; then ok=yes; fi
check "Latest backup can be downloaded without credentials" "$ok"

echo
if [ "$failed" -eq 0 ]; then
  echo "All checks passed."
else
  echo "$failed check(s) failed."
  exit 1
fi
