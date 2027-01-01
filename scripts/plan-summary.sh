#!/bin/bash
# Prints which resources a saved plan changes, without any values.
# Usage: scripts/plan-summary.sh infra/tfplan
# Exit code 2 means that the plan deletes or replaces something.
set -euo pipefail

cd "$(dirname "$1")"
changes="$(terraform show -json "$(basename "$1")" \
  | jq -r '.resource_changes[] | select(.mode == "managed" and .change.actions != ["no-op"])
      | "\(.change.actions | join("+")) \(.address)"')"

count() { grep -cE "$1" <<< "$changes" || true; }
[ -n "$changes" ] && printf '%s\n\n' "$changes"
echo "Plan: $(count '^(create|delete\+create|create\+delete) ') to add, $(count '^update ') to change, $(count '^[a-z+]*delete') to destroy."
if grep -qE '^[a-z+]*delete' <<< "$changes"; then exit 2; fi
