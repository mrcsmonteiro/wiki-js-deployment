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
