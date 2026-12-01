# Migration to Wiki.js 3 (blue/green)

Wiki.js 3 cannot be upgraded in place from 2.x: it needs a fresh install on PostgreSQL 17
or 18, then an export from 2.x and an import into 3.x. So the 3.x host ("green") is built
next to the 2.x host ("blue"), rehearsed on a staging name, and the production name moves
to it with one variable. Blue keeps running until the end and is the rollback.

| Phase | What | Downtime |
|---|---|---|
| 2 | Switch from Terraform to OpenTofu (no infrastructure change) | none |
| 3 | Build green: private subnet, NAT instance, v3 host, VPC origin, WAF, staging name | none |
| 4 | Rehearse: export, import, check, guest test | none |
| 5 | Cut over: freeze blue, final import, `prod_origin = "v3"` | about 1 hour read-only |
| 6 | Retire blue, connect Claude to the MCP server | none |

Phase 1 (content clean-up) happens in the `wiki-content` repository.

## What changes in the design

- **No public origin.** Today CloudFront reaches the host over plain HTTP on a public
  record, and the security group allows 80 and 443 from anywhere. Green sits in a private
  subnet with no public IP; CloudFront reaches it through a
  [VPC origin](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-vpc-origins.html),
  and its security group allows only CloudFront's origin-facing prefix list on port 80.
- **Outbound through a NAT instance** ([fck-nat](https://github.com/RaJiska/terraform-aws-fck-nat),
  t4g.nano in an auto scaling group with a static ENI). S3 goes through a free gateway endpoint.
- **AWS WAF** in front: per-IP rate limit, IP reputation, known bad inputs, and the common
  rule set with the body rules set to count (wiki pages are full of code).
- **No key pair.** Shell access is SSM Session Manager only.
- **t4g.medium** (4 GiB) for PostgreSQL 17, Wiki.js 3 and Puppeteer.

---

## Phase 2: switch to OpenTofu

1. Back up the state object (the state bucket is versioned, but take a copy anyway):

   ```bash
   aws s3 cp "s3://<state-bucket>/wiki-js-deployment/aws/marcosms-prod/wikijs/terraform.tfstate" \
     "./state-backup-$(date +%Y%m%d).tfstate" --profile <deployments-profile>
   ```

2. Install OpenTofu at the pinned version (`.opentofu-version`), e.g. `brew install opentofu`
   or `tofuenv install`.
3. Check out only the OpenTofu commit (before the v3 changes) and initialise:

   ```bash
   cd terraform
   rm -rf .terraform
   tofu init -backend-config=backend-prod.hcl
   tofu providers lock -platform=darwin_arm64 -platform=linux_amd64 -platform=linux_arm64
   tofu plan
   ```

4. The plan must say **No changes**. The Terraform lock file was removed, so OpenTofu picks
   the newest AWS provider 6.x. If the plan shows changes that come only from the provider
   version, pin `version = "6.69.1"` (the version Terraform had locked), re-run, and move up
   later on its own.
5. Commit `terraform/.terraform.lock.hcl`.

Rollback: Terraform still reads the state as long as no OpenTofu-only feature (such as
state encryption) is turned on.

## Phase 3: build green

1. Pin the images and check they have arm64 builds:

   ```bash
   scripts/pin-images.sh ghcr.io/requarks/wiki:3.0.1 postgres:17-alpine
   ```

   Paste the `tag@sha256:...` values into `packer/v3.pkrvars.hcl`. If Wiki.js 3 has no
   arm64 image, switch `v3_instance_type` to `t3.medium` and the Packer source filter to amd64.

2. Build the image and record its ID:

   ```bash
   packer build -var-file=packer/v3.pkrvars.hcl packer
   # terraform.tfvars: wikijs_v3_ami_id = "<ami from packer/manifest.json>"
   ```

3. Plan and apply. The plan should only **add** resources (subnet, route table, S3
   endpoint, NAT module, security group and rules, data volume, instance, attachment, VPC
   origin, WAF web ACL, staging distribution, DNS records). The staging name uses the
   existing `*.marcosms.com.au` certificate. Nothing existing changes while `prod_origin = "legacy"`.

   ```bash
   tofu plan -out tfplan && tofu apply tfplan && rm -f tfplan
   ```

   The VPC origin takes up to 15 minutes to deploy.

4. First boot: format and mount the data volume (once), then start Wiki.js.

   ```bash
   aws ssm start-session --target "$(tofu output -raw wikijs_v3_instance_id)"
   lsblk                                       # the 20 GiB disk without partitions
   sudo mkfs.ext4 -L app-data /dev/<nvme-device>
   sudo mount -a && df -h /data
   sudo systemctl restart docker
   sudo systemctl start wikijs && sudo systemctl status wikijs --no-pager
   ```

5. Open `https://wiki-next.marcosms.com.au` and finish setup with a temporary admin account.

## Phase 4: rehearse

1. On blue: **Administration > Utilities > Export for Wiki.js 3.x**, download the package.
2. On green: **Administration > Utilities > Import from Wiki.js 2.x**, upload it.
3. Check on green:
   - 265 pages and 77 tags, both editors (CKEditor and Markdown), Mermaid diagrams render
   - search finds text inside pages
   - users, groups and page rules came across; **private paths are not readable as a guest**
     (open `/en/private` signed out, and run the guest search below)
   - WAF: in CloudWatch, look at the `aws-common` counts while editing a few code-heavy pages
4. Git storage: point green at a **separate branch** (for example `v3`) of `wiki-content`,
   never `main` while blue is syncing. Compare the branch with `main` before cutover; v3 may
   lay files out differently.
5. Login: add an IAM Identity Center custom SAML application for the wiki (management
   account), configure the SAML strategy in Wiki.js, test sign-in with MFA, keep one local
   admin as break-glass, and turn off self-registration.

Guest search test (expect only `index/...` paths):

```bash
curl -s https://wiki-next.marcosms.com.au/graphql -H 'content-type: application/json' \
  -d '{"query":"{ pages { search(query:\"terraform\") { results { path title } } } }"}'
```

(Wiki.js 3 may expose a different API; if this query fails, use the signed-out browser test.)

## Phase 5: cut over

1. Announce a freeze to yourself: no edits on blue. In blue, turn Git storage sync off.
2. Final export from blue, import into green (or re-import over the rehearsal data).
3. Point green's Git storage at `main`.
4. Flip production to green:

   ```bash
   # terraform.tfvars
   prod_origin = "v3"
   tofu plan   # expect: wikijs_cdn origin, cache behaviour and web ACL change in place
   tofu apply
   ```

   CloudFront deploys in a few minutes. DNS does not change.

5. Move monitoring and patching to green: in `monitoring.tf`, `dashboard.tf` and
   `patching.tf`, replace `aws_instance.wikijs_prod` / the `wiki-js-prod` Name tag with the
   v3 host (separate change, plan and apply).
6. **PCA** moved to green on 2026-11-27 (see "PCA Practice on the Wiki.js 3 host" below).

Rollback: set `prod_origin = "legacy"` and apply. Blue is unchanged, so it serves again
within minutes (re-enable its Git sync if you turned it off).

## Phase 6: retire blue and connect Claude

1. Blue was stopped and its data volume snapshotted on 2026-11-30, after PCA moved; it is
   removed in a separate change after two weeks (instance, Elastic IP, origin record, old
   security group; tracker 09.018). The `wiki-js-legacy` t3.micro was removed on 2026-11-30.
   Remove `prevent_destroy` and `disable_api_termination` deliberately, one resource at a
   time: protection off in one apply, delete the block in the next.
2. Set `enable_v3_staging = false` and apply.
3. Wiki.js MCP server (done 2026-11-27): **Administration > MCP** on, with only the read
   tool groups (Search & Browse, Read Pages, Page History); API access on. claude.ai
   connects through OAuth (custom connector `https://wiki.marcosms.com.au/_mcp`, dynamic
   client registration) and the consent grants Pages and MCP at Read for 90 days.
   Settings, renewal and troubleshooting: wiki page `/en/private/wiki/claude-wiki-connector`.

## PCA Practice on the Wiki.js 3 host

PCA (docker compose project `pca-practice`: an nginx web container on `127.0.0.1:8088`
and a stdlib Python API with a SQLite database) runs on the Wiki.js 3 host.

| Piece | Where |
|---|---|
| App files (web, media, compose file, `deploy/backup.sh`) | data volume, `/data/pca-exam-platform`, bind-mounted at `/opt/pca-exam-platform` |
| Database | Docker volume `pca-practice_pca-data` (Docker data-root on the data volume) |
| Basic Auth users | `/data/secrets/pca-htpasswd` (data volume only; never in the image or Git) |
| Host nginx vhost, `pca.service`, `pca-backup.timer` | Ansible role `pca` (in the AMI when `pca_on_host = true`) |
| Edge | `terraform/pca_v3.tf`: its own CloudFront distribution on the shared VPC origin and WAF, `*.marcosms.com.au` certificate; `pca_origin` picks where DNS points |
| Backups | `pca-backup.timer` dumps SQLite at 03:15 UTC to `/data/backups/pca`; `wikijs-backup` uploads it at 03:30 (`App=pca` metric and alarm) |

Releases follow PCA's own `DEPLOY.md`, with two differences on this host: the host vhost
comes from the `pca` role (ignore section A6 and certbot), and the stack is restarted with
`sudo systemctl restart pca` or `docker compose up -d --build` in `/opt/pca-exam-platform`.

The move (2026-11-27) used `~/code/patches/09-015-pca-move.sh` (`export` on the 2.x host,
`import` on the v3 host, `rollback`), with `pca_migration = true` for a temporary S3
hand-off under `migration/` in the backup bucket, then `pca_origin = "v3"`.

## Upgrading Wiki.js

The host is disposable: an upgrade bakes a new AMI and replaces the instance.
The data volume (database, Docker data-root) moves across untouched, and
Wiki.js runs its own database migrations on first start.

1. Pin the new images and update `packer/v3.pkrvars.hcl`:
   `scripts/pin-images.sh ghcr.io/requarks/wiki:<version> postgres:17-alpine`
2. Build the AMI: `packer build -var-file=packer/v3.pkrvars.hcl packer`
3. Stop Wiki.js and snapshot the data volume (consistent restore point):
   `sudo systemctl stop wikijs` over SSM, then
   `aws ec2 create-snapshot --volume-id <wikijs_v3_data_volume_id> --description "before Wiki.js <version>"`
4. Turn termination protection off:
   `tofu apply -var v3_termination_protection=false`
5. Set `wikijs_v3_ami_id` in `terraform.tfvars` to the new AMI, then replace the host:
   `tofu apply -var v3_termination_protection=false -replace=aws_instance.wikijs_v3`
   CloudFront cannot update a VPC origin in use, so this creates a new VPC origin for the
   new instance, moves the distribution to it and deletes the old one (create_before_destroy).
   Each VPC origin and distribution change takes several minutes to deploy.
6. Check the site (`/index` as a guest, admin sign-in, Administration → System Info shows the new version), then turn protection back on: `tofu apply`.

If `wikijs.service` fails on the new host with "RWLayer of container ... is
unexpectedly nil", the Docker image store changed under the old containers.
The data is in named volumes, so recreate the containers:
`sudo docker rm -f wikijs_db wikijs && sudo systemctl restart wikijs`.

Rollback: replace the instance again with the previous AMI and restore the data
volume from the snapshot taken in step 3 (database migrations are one-way).

### Growing the root volume

With Docker's containerd image store the images live on the root disk
(`/var/lib/containerd`), not on `/data`. A new host gets `v3_root_volume_size`
and cloud-init grows the partition on first boot. To grow the running host,
raise `v3_root_volume_size`, run `tofu apply` (an in-place EBS change, no
replacement), then grow the partition and filesystem over SSM:
`growpart /dev/nvme0n1 1 && resize2fs /dev/nvme0n1p1 && df -h /`.

## Login: IAM Identity Center (SAML)

Identity Center cannot create a customer managed SAML 2.0 application through its
API, so this part lives in the console (management account, Identity Center →
Applications → Customer managed). Everything else is in Wiki.js admin.

| Where | Setting | Value |
|---|---|---|
| Identity Center app "Wiki.js" | Application ACS URL | `https://<wiki host>/_api/auth/44e69006-fffa-4f4a-ae78-ae16c391faf3/callback` |
| | Application SAML audience | `https://wiki.marcosms.com.au/saml` (stable; never changes) |
| | Attribute `Subject` | `${user:email}`, format `emailAddress` |
| | Attribute `http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress` | `${user:email}` |
| | Attribute `http://schemas.xmlsoap.org/ws/2005/05/identity/claims/name` | `${user:name}` |
| | Assigned users | Marcos |
| Wiki.js strategy "AWS IAM Identity Center" | Entry point | the app's IAM Identity Center sign-in URL |
| | Issuer | `https://wiki.marcosms.com.au/saml` |
| | Certificate | the app's IAM Identity Center certificate (expires 2031-11-26) |
| | Require signed assertions / requested auth context | on / disabled (MFA sign-ins send a different context) |
| | Self-registration | off: only existing accounts can sign in |
| Wiki.js security | `trustProxy` | on (nginx passes only the CloudFront-appended client IP and `X-Forwarded-Proto https`) |

Wiki.js matches SAML logins to accounts by email: the Marcos account uses the
Identity Center user's email. The local Administrator account (passkey + 2FA)
is the break-glass login; keep Local Authentication on the login screen.

At cutover, change the Identity Center app's ACS URL and application start URL
from `wiki-next.` to `wiki.`. Before the Identity Center certificate expires,
download the new one from the app and paste it into the strategy (several can
be joined with `|` during the rotation).

## n8n (separate stack)

n8n runs on its own host, isolated from Wiki.js. It shares only the VPC, the NAT
instance, the private route table, the data-volume KMS key, the backup bucket, the
alerts topic, the WAF web ACL and the wildcard certificate. Everything else is its own,
in a separate OpenTofu state under `terraform/n8n/`.

| Piece | Where |
|---|---|
| Network | private subnet `n8n-prod-private-subnet`, no public IP; SG allows only CloudFront's origin-facing prefix list on port 80 |
| Host | t4g.small, IMDSv2 (hop limit 1), termination protection, 16 GiB root, 10 GiB encrypted data volume at `/data` (`prevent_destroy`, Control Tower daily backup tag) |
| Image | `packer/n8n` with the Ansible roles `base`, `hostname`, `cwagent`, `tailscale`, `n8n`; pins in `packer/n8n/n8n.pkrvars.hcl` |
| Containers | `n8n`, `n8n_runners` (external task runners, JS and Python), `n8n_db` (Postgres 17); compose in `/opt/n8n`, started by `n8n.service` |
| Secrets | SSM Parameter Store `/n8n/prod/*` (SecureString), created once by `scripts/n8n-init-ssm.sh`; rendered to files at start by `n8n-render-config` |
| Egress | `n8n-firewall.service` loads the `N8N-EGRESS` chain before Docker: containers reach the internet through the NAT, but not the VPC or the metadata service |
| Editor | private, over Tailscale only (`tailscale serve` on 443, node `app-1`, `tag:n8n`, Tailnet Lock). Public API and MCP server are off |
| Public webhooks | `terraform/n8n/edge.tf`: own CloudFront distribution on a VPC origin, shared WAF, wildcard certificate. Only listed production webhook paths pass |
| Monitoring | CloudWatch agent (namespace `WikiJsProd`), `AppUp` and `BackupSucceeded` with `App=n8n`, alarms `n8n-prod-*` to the shared alerts topic |
| Backups | `n8n-backup.timer` at 03:45 UTC: `pg_dump` to `/data/backups/n8n` (7 days) and S3 `n8n/`; plus the Control Tower snapshot of the data volume |
| Patching | `terraform/n8n/patching.tf`: Sunday 03:00 Melbourne, install and reboot if needed, daily scan, email on failure |

The webhook hostname and the allowlist are not in this repository. They live in the
git-ignored `terraform/n8n/terraform.tfvars` (and `n8n_hooks_host` in
`terraform/terraform.tfvars` for the WAF rules) and reach the host through SSM.

### Public webhook allowlist

Three layers enforce the same list, so one mistake does not open the editor:

1. **CloudFront Function** (viewer request): exact path and method, anything else is 404.
2. **WAF** (rules in the Wiki.js stack, scoped to the webhook host): 404 for any path not
   in the regex pattern set `n8n-prod-hooks-paths`, and a per-IP rate limit.
3. **nginx** on the host: one exact `location` per path, generated from
   `/n8n/prod/public-webhook-paths`; the default server is 404.

Test URLs (`/webhook-test/`), waiting and form URLs, the REST API, the editor and
`/healthz` are never public.

### Adding a public webhook

1. In n8n, build the workflow with a Webhook node. Keep the default UUID path. Add
   authentication on the node (header auth) or check a signature in the workflow, and
   activate the workflow.
2. Add the path (the part after `/webhook/`) and its methods to `n8n_public_webhooks` in
   `terraform/n8n/terraform.tfvars`:

   ```hcl
   n8n_public_webhooks = [
     { path = "<uuid>", methods = ["POST"] },
   ]
   ```

3. `tofu plan` in `terraform/n8n`: expect in-place updates to the CloudFront Function,
   the regex pattern set and the SSM parameter only. Then `tofu apply`. The WAF rule
   references the pattern set, so the Wiki.js stack needs no change.
4. On the host (SSM session): `sudo /usr/local/sbin/n8n-render-config`. It rewrites the
   nginx include and reloads nginx without restarting n8n.
5. From your machine: `scripts/n8n-edge-test.sh <hooks host> <uuid>`. The listed path must
   not return 404; everything else must. Then call the webhook for real and check the
   execution in n8n.

Removing a webhook is the same in reverse. At most 10 paths (one regex pattern set).

### First boot (new data volume only)

A replaced instance reuses the existing data volume and needs none of this. A brand-new
volume needs, over SSM:

```bash
sudo mkfs.ext4 -L app-data /dev/nvme1n1   # only on an empty volume
sudo mount -a
sudo systemctl restart docker
sudo systemctl start tailscaled n8n-tailscale   # needs a pre-signed key in /n8n/prod/tailscale-auth-key
sudo systemctl start n8n
```

Then create the owner account with 2FA in the editor, and delete the Tailscale key from SSM.

### Upgrading n8n

Same pattern as Wiki.js: bake a new AMI and replace the instance. The data volume
(database, Docker data-root, Tailscale state) moves across, so the node keeps its
tailnet identity and needs no new key.

1. Read the release notes and the security advisories. n8n and the runners must be the
   same version.
2. Pin the images and update `packer/n8n/n8n.pkrvars.hcl`:
   `scripts/pin-images.sh n8nio/n8n:<version> n8nio/runners:<version> postgres:17-alpine`
3. Build: `packer build -var-file=packer/n8n/n8n.pkrvars.hcl packer/n8n`
4. Restore point, over SSM: `sudo systemctl start n8n-backup.service` (fresh dump in S3),
   then `sudo systemctl stop n8n`, then from your machine
   `aws ec2 create-snapshot --volume-id <n8n_data_volume_id> --description "before n8n <version>"`.
5. In `terraform/n8n`: set `n8n_ami_id` to the new AMI, then
   `tofu apply -var n8n_termination_protection=false -replace=aws_instance.n8n`.
   The VPC origin is replaced with the instance and the distribution moves to it (several
   minutes). Alarms and the patch window follow the new instance ID.
6. Check: `systemctl is-active` on the n8n units, `docker ps` (three containers up), the
   editor over Tailscale (Settings shows the new version, both runners connected),
   `scripts/n8n-edge-test.sh <hooks host> <paths>`, then `tofu apply` to turn protection
   back on.

Rollback: replace again with the previous AMI and restore the data volume from the
snapshot. Database migrations are one-way.

**Major version 3.x.** The move from 2.x to 3.x is one-way. Before it:

- Wait until 3.x is the stable release and has had its first patch release.
- Run n8n's Migration Report on the 2.x host and fix everything it flags.
- Read the 3.x breaking changes for environment variables and task runners, and update
  the compose template before baking the AMI.
- Take the restore point in step 4 and keep the snapshot until 3.x has run for a week.

### Restoring the database

The dump alone is not enough: credentials in it are encrypted with
`/n8n/prod/encryption-key` (a copy is in the password manager). On a host with the same
key, over SSM:

```bash
sudo systemctl stop n8n
sudo docker compose -f /opt/n8n/docker-compose.yml up -d db
sudo docker exec -i n8n_db sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' < <dump file>
sudo systemctl start n8n
```

The dumps are in the backup bucket under `n8n/`; the instance role can only write there,
so download one with your own session and copy it over (for example through S3 with a
pre-signed URL).
