#!/bin/bash
# Hides addresses and account details. The pipeline logs of this repository are public.
# Usage: some-command 2>&1 | scripts/mask-output.sh
set -euo pipefail

sed -E \
  -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/<EMAIL>/g' \
  -e 's/[A-Za-z0-9.-]+\.elb\.amazonaws\.com/<LOAD_BALANCER>/g' \
  -e 's/aws-security-lab-(tfstate|backup|audit)-[0-9a-f]+/<BUCKET>/g' \
  -e 's/(^|[^0-9.])[0-9]{1,3}(\.[0-9]{1,3}){3}/\1<IP>/g' \
  -e 's/(^|[^0-9])[0-9]{12}([^0-9]|$)/\1<ACCOUNT>\2/g' \
  -e 's/ssh-ed25519 [A-Za-z0-9+\/=]+/<SSH_KEY>/g'
