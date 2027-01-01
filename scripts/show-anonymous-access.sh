#!/bin/bash
# Shows who used the public backup bucket without credentials.
# Usage: scripts/show-anonymous-access.sh [yyyy/mm/dd]   (default: today, UTC)
# New requests appear after about 5 to 15 minutes. Needs AWS credentials in the environment.
set -euo pipefail

REGION="${AWS_REGION:-us-east-1}"
INFRA="$(cd "$(dirname "$0")/../infra" && pwd)"
DAY="${1:-$(date -u +%Y/%m/%d)}"
export AWS_PAGER=""

if [[ ! "$DAY" =~ ^[0-9]{4}/[0-9]{2}/[0-9]{2}$ ]]; then
  echo "Write the day as yyyy/mm/dd." >&2
  exit 1
fi

audit="$(terraform -chdir="$INFRA" output -raw audit_bucket)"
backup="$(terraform -chdir="$INFRA" output -raw backup_bucket)"
account="$(aws sts get-caller-identity --query Account --output text)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
aws s3 cp --recursive --only-show-errors --region "$REGION" \
  "s3://$audit/AWSLogs/$account/CloudTrail/$REGION/$DAY/" "$tmp/"

# Requests without credentials have no account number. Addresses are shortened.
rows="$(find "$tmp" -name '*.json.gz' -exec gzip -dc {} + \
  | jq -r --arg bucket "$backup" '
      .Records[]
      | select(.eventSource == "s3.amazonaws.com" and .requestParameters.bucketName == $bucket)
      | select(.userIdentity.type == "AWSAccount" and ((.userIdentity.accountId // "") | test("^[0-9]{12}$") | not))
      | [ .eventTime,
          .eventName,
          (.errorCode // "allowed"),
          (.sourceIPAddress | if test("^[0-9]+(\\.[0-9]+){3}$") then sub("\\.[0-9]+\\.[0-9]+$"; ".x.x") else sub("^(?<a>[^:]*:[^:]*):.*"; "\(.a):x") end),
          (.requestParameters.key // "-"),
          ((.additionalEventData.bytesTransferredOut // 0) | tostring) ]
      | @tsv' | sort)"

if [ -z "$rows" ]; then
  echo "No anonymous access on $DAY (UTC) so far."
  exit 0
fi
printf 'TIME\tACTION\tRESULT\tADDRESS\tFILE\tBYTES\n%s\n' "$rows" | column -t -s "$(printf '\t')"
