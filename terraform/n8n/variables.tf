variable "account_id" {
  description = "AWS account ID of the workload account, used as an allowed_account_ids guard. Set in terraform.tfvars."
  type        = string
}

variable "aws_profile" {
  description = "Named AWS CLI profile for the workload account (marcosms-prod)."
  type        = string
  default     = "marcosms-prod-admin"
}

variable "aws_region" {
  description = "Region of the workload."
  type        = string
  default     = "ap-southeast-2"
}

# Shared pieces owned by the Wiki.js stack (../), looked up by their Name tags.
variable "shared_name_prefix" {
  description = "Name tag prefix of the shared network and backup bucket created by the Wiki.js stack."
  type        = string
  default     = "wiki-js-prod"
}

variable "n8n_subnet_cidr_block" {
  description = "CIDR block of the n8n private subnet (same AZ as the wiki's, same NAT route)."
  type        = string
  default     = "10.0.3.0/24"
}

variable "n8n_ssm_prefix" {
  description = "SSM Parameter Store path for n8n's settings and secrets (SecureString values are created by hand, never in this repo or in state)."
  type        = string
  default     = "/n8n/prod"
}

# --- Instance (instance.tf) ---------------------------------------------------------

variable "n8n_ami_id" {
  description = "Packer-built n8n image (packer/n8n/manifest.json). Set in terraform.tfvars."
  type        = string
}

variable "n8n_instance_type" {
  description = "Instance type of the n8n host (arm64)."
  type        = string
  default     = "t4g.small"
}

variable "n8n_root_volume_size" {
  description = "Size in GiB of the root volume. Docker's containerd image store keeps the pulled images on the root disk."
  type        = number
  default     = 16
}

variable "n8n_data_volume_size" {
  description = "Size in GiB of the data volume (Docker data-root with the database, Tailscale state, local backups)."
  type        = number
  default     = 10
}

variable "n8n_termination_protection" {
  description = "EC2 termination protection. Set to false only for the apply that replaces the instance (upgrades)."
  type        = bool
  default     = true
}

variable "n8n_webhook_host" {
  description = "Public webhook host name (CloudFront alias). Set in terraform.tfvars: kept out of this public repo."
  type        = string
}

# --- Monitoring (monitoring.tf) -------------------------------------------------------

variable "n8n_alarm_actions_enabled" {
  description = "Send alarm notifications. False until the first boot is finished (the host is expected to look down until then)."
  type        = bool
  default     = false
}

variable "n8n_log_retention_days" {
  description = "Days to keep the n8n host logs in CloudWatch Logs."
  type        = number
  default     = 30
}

variable "alerts_topic_name" {
  description = "SNS topic for alarms, owned by the Wiki.js stack."
  type        = string
  default     = "wiki-js-prod-alerts"
}

variable "data_volume_key_alias" {
  description = "KMS key for the data volume, owned by the Wiki.js stack (shareable with the central backup account)."
  type        = string
  default     = "alias/wiki-js-prod-data"
}

# --- Public webhooks (edge.tf) ----------------------------------------------------------

variable "n8n_public_webhooks" {
  description = <<-EOT
    Production webhook paths that are reachable from the internet: the part after
    /webhook/ (use n8n's default UUID paths) and the allowed methods. Everything
    else on the webhook host is 404. Set in terraform.tfvars: kept out of this
    public repo. Enforced by the CloudFront Function, the shared WAF (regex
    pattern set, read by the Wiki.js stack) and nginx on the host.
  EOT
  type = list(object({
    path    = string
    methods = optional(list(string), ["POST"])
  }))
  default = []

  validation {
    condition     = alltrue([for w in var.n8n_public_webhooks : can(regex("^[A-Za-z0-9][A-Za-z0-9/_-]{0,199}$", w.path))])
    error_message = "Each path is the part after /webhook/: letters, digits, '/', '_' and '-' only."
  }

  validation {
    condition     = alltrue([for w in var.n8n_public_webhooks : length(w.methods) > 0 && alltrue([for m in w.methods : contains(["GET", "POST", "PUT", "PATCH"], m)])])
    error_message = "Methods must be one or more of GET, POST, PUT, PATCH."
  }

  validation {
    condition     = length(var.n8n_public_webhooks) <= 10
    error_message = "At most 10 public webhooks (one WAF regex pattern set holds 10 patterns)."
  }
}

variable "public_zone_name" {
  description = "Public Route 53 hosted zone for the webhook host."
  type        = string
  default     = "marcosms.com.au"
}

variable "certificate_domain" {
  description = "Existing ACM certificate (us-east-1) that covers the webhook host."
  type        = string
  default     = "*.marcosms.com.au"
}

variable "shared_web_acl_name" {
  description = "WAF web ACL (CloudFront scope) owned by the Wiki.js stack; host-scoped n8n rules live there."
  type        = string
  default     = "wiki-js-v3-edge"
}

# --- Patching (patching.tf) -----------------------------------------------------------

variable "n8n_patch_window_schedule" {
  description = "Weekly patch window, in the window's own timezone (Australia/Melbourne). Default: Sunday 03:00, one hour after the wiki host."
  type        = string
  default     = "cron(0 3 ? * SUN *)"
}
