# n8n image build:
#   packer build -var-file=packer/n8n/n8n.pkrvars.hcl packer/n8n
#
# Pin all three by digest with scripts/pin-images.sh before building; n8n and the
# runners must be the same version. Upgrades: docs/migration-v3.md (n8n section).

ami_name_prefix = "n8n-prod"

# Pinned with scripts/pin-images.sh on 2026-12-01 (all have linux/arm64 builds).
# 2.49.9 is the current stable (GitHub "Latest"); it includes the fixes for the
# advisories published up to 2026-11-26.
n8n_image          = "n8nio/n8n:2.49.9@sha256:ad0b4e4601b7bdc1bcf21aa19532001536e6db37410854a5bd8558351f08eeea"
n8n_runners_image  = "n8nio/runners:2.49.9@sha256:8d1fcd5f0f2d441f1adb24e890faaab9be2fa69167c74361cb440acaab30465f"
n8n_postgres_image = "postgres:17-alpine@sha256:f9cf3e1f0066f0eb0c48707d864f0ac5941e9ff454a072077d97a4d278d07d73"

# t4g.small (2 GiB) plus a 1 GiB swap file.
n8n_mem_limit          = "900m"
n8n_runners_mem_limit  = "512m"
n8n_postgres_mem_limit = "384m"
