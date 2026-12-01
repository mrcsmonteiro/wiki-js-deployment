#!/usr/bin/env bash
# Creates n8n's SecureString parameters in SSM Parameter Store with random
# values (tracker 09.019). Never prints a value and never overwrites an existing
# parameter, so it is safe to run again.
#
#   AWS_PROFILE=marcosms-prod-admin AWS_REGION=ap-southeast-2 scripts/n8n-init-ssm.sh
#
# Values are 64 hex characters (fits the A-Z a-z 0-9 _ - rule in
# n8n-render-config). The key goes in through a private temporary file, not on
# the command line, so it never shows in the process list.
set -euo pipefail
umask 077

prefix=${N8N_SSM_PREFIX:-/n8n/prod}
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

for name in encryption-key db-password runners-auth-token; do
  param="$prefix/$name"
  if aws ssm get-parameter --name "$param" --query Parameter.Name --output text > /dev/null 2>&1; then
    echo "exists, left unchanged: $param"
    continue
  fi
  openssl rand -hex 32 | tr -d '\n' > "$tmp"
  aws ssm put-parameter --name "$param" --type SecureString --value "file://$tmp" \
    --description "n8n (tracker 09.019), created by scripts/n8n-init-ssm.sh" \
    --tags Key=Application,Value=n8n Key=ManagedBy,Value=script > /dev/null
  : > "$tmp"
  echo "created: $param"
done
