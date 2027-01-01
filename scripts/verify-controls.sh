#!/bin/bash
# Checks the preventive and detective controls. Creates no servers, only one extra backup.
# Needs AWS credentials in the environment and the SSH key.
set -uo pipefail

REGION="${AWS_REGION:-us-east-1}"
OTHER_REGION=us-west-2
KEY="${SSH_KEY:-$HOME/.ssh/aws-security-lab}"
ROLE=aws-security-lab-db
INFRA="$(cd "$(dirname "$0")/../infra" && pwd)"
export AWS_PAGER="" AWS_REGION="$REGION"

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
  detail="$(printf '%s' "$detail" | grep -v '^$' | head -1 | sed -E 's/[0-9]{1,3}(\.[0-9]{1,3}){3}/<IP>/g; s/[0-9]{12}/<ACCOUNT>/g; s/Encoded authorization.*//' | cut -c1-140)"
  [ -n "$detail" ] && printf ' (%s)' "$detail"
  printf '\n'
}

output() { terraform -chdir="$INFRA" output -raw "$1"; }
if ! host="$(output db_public_ip)" || ! bucket="$(output backup_bucket)" || ! trail="$(output trail_name)"; then
  echo "FAIL    cannot read terraform output, check your AWS login"
  exit 1
fi

# The server key changes with every rebuild, so it is only kept for this run.
remote() {
  ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 -o LogLevel=ERROR \
    -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$tmp/known_hosts" \
    "ubuntu@$host" "$1" 2>&1 </dev/null
}

echo "Preventive"
boundary="$(aws iam get-role --role-name "$ROLE" --query Role.PermissionsBoundary.PermissionsBoundaryArn --output text 2>&1)"
case "$boundary" in */aws-security-lab-db-boundary) ok=yes ;; *) ok=no ;; esac
check "Server role has a permissions boundary" "$ok" "${boundary##*/}"

# Uses image and subnet of the server itself. --dry-run only asks for permission.
read -r image subnet <<< "$(aws ec2 describe-instances \
  --filters Name=tag:Name,Values=aws-security-lab-db Name=instance-state-name,Values=running \
  --query 'Reservations[0].Instances[0].[ImageId,SubnetId]' --output text 2>/dev/null)"
try_start() {
  remote "aws ec2 run-instances --dry-run --region $REGION --image-id $image --subnet-id $subnet --instance-type $1"
}

answer="$(try_start t3.micro)"
case "$answer" in *DryRunOperation*) ok=yes ;; *) ok=no ;; esac
check "Server may start a small VM (t3.micro)" "$ok" "$answer"

answer="$(try_start g5.xlarge)"
case "$answer" in *UnauthorizedOperation*) ok=yes ;; *) ok=no ;; esac
check "Server may not start a GPU VM (g5.xlarge)" "$ok" "$answer"

answer="$(remote "aws ec2 describe-vpcs --region $OTHER_REGION")"
case "$answer" in *UnauthorizedOperation*) ok=yes ;; *) ok=no ;; esac
check "Server may not use another region ($OTHER_REGION)" "$ok" "$answer"

# Shows only the name, never the password.
answer="$(remote "aws ssm get-parameter --region $REGION --name /security-lab/mongodb/backup --with-decryption --query Parameter.Name --output text")"
[ "$answer" = /security-lab/mongodb/backup ] && ok=yes || ok=no
check "Server can still read its own passwords" "$ok" "$answer"

answer="$(remote 'sudo systemctl start mongo-backup.service && echo done')"
[ "$answer" = "done" ] && ok=yes || ok=no
check "Backup still works" "$ok" "$answer"

echo
echo "Detective"
logging="$(aws cloudtrail get-trail-status --name "$trail" --query IsLogging --output text 2>&1)"
selected="$(aws cloudtrail get-event-selectors --trail-name "$trail" \
  --query 'EventSelectors[].DataResources[].Values[]' --output text 2>&1)"
case "$logging $selected" in "True "*"arn:aws:s3:::$bucket/"*) ok=yes ;; *) ok=no ;; esac
check "CloudTrail records access to the backup bucket" "$ok" "logging: $logging"

detector="$(aws guardduty list-detectors --query 'DetectorIds[0]' --output text 2>&1)"
features="$(aws guardduty get-detector --detector-id "$detector" \
  --query "[Status, Features[?Name=='S3_DATA_EVENTS'].Status | [0], Features[?Name=='EKS_AUDIT_LOGS'].Status | [0]]" \
  --output text 2>&1 | tr '\t' ' ')"
[ "$features" = "ENABLED ENABLED ENABLED" ] && ok=yes || ok=no
check "GuardDuty watches S3 access and EKS audit logs" "$ok" "$features"

recorder="$(aws configservice describe-configuration-recorder-status \
  --query "ConfigurationRecordersStatus[?name=='aws-security-lab'].[recording, lastStatus] | [0]" --output text 2>&1 | tr '\t' ' ')"
case "$(printf '%s' "$recorder" | tr '[:upper:]' '[:lower:]')" in "true success") ok=yes ;; *) ok=no ;; esac
check "AWS Config records changes" "$ok" "$recorder"

# The findings must name our own resources, not just any.
group="$(aws ec2 describe-security-groups --filters Name=group-name,Values=aws-security-lab-db \
  --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null)"
server="$(aws ec2 describe-instances \
  --filters Name=tag:Name,Values=aws-security-lab-db Name=instance-state-name,Values=running \
  --query 'Reservations[0].Instances[0].InstanceId' --output text 2>/dev/null)"
found_by_config() {
  local label="$1" rule="$2" resource="$3" found
  found="$(aws configservice get-compliance-details-by-config-rule --config-rule-name "aws-security-lab-$rule" \
    --compliance-types NON_COMPLIANT \
    --query 'EvaluationResults[].EvaluationResultIdentifier.EvaluationResultQualifier.ResourceId' --output text 2>&1 | tr '\t' '\n')"
  if [ -n "$resource" ] && [ "$resource" != None ] && grep -qxF "$resource" <<< "$found"; then
    check "$label" yes "NON_COMPLIANT"
  else
    check "$label" no "not reported, a new rule needs some minutes"
  fi
}
found_by_config "AWS Config reports the public bucket" public-bucket "$bucket"
found_by_config "AWS Config reports the open SSH port" public-ssh "$group"
found_by_config "AWS Config reports the public server" public-server "$server"

echo
if [ "$failed" -eq 0 ]; then
  echo "All checks passed."
else
  echo "$failed check(s) failed."
  exit 1
fi
