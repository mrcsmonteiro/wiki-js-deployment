# Read-only lookups of what the Wiki.js stack (../) owns and n8n uses. Nothing
# here is managed by this stack; renaming one of these in the wiki stack breaks
# the lookup at plan time, not at apply time.

data "aws_vpc" "main" {
  tags = { Name = "${var.shared_name_prefix}-vpc" }
}

# The wiki's private subnet, only to place n8n in the same AZ (EBS and the NAT).
data "aws_subnet" "wiki_private" {
  vpc_id = data.aws_vpc.main.id
  tags   = { Name = "${var.shared_name_prefix}-private-subnet" }
}

# Default route through the fck-nat instance and the S3 gateway endpoint.
data "aws_route_table" "private" {
  vpc_id = data.aws_vpc.main.id
  tags   = { Name = "${var.shared_name_prefix}-private-rt" }
}

data "aws_ec2_managed_prefix_list" "cloudfront_origin_facing" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

# Same naming pattern as ../backups.tf (account-regional namespace).
data "aws_s3_bucket" "backups" {
  bucket = "${var.shared_name_prefix}-backups-${var.account_id}-${var.aws_region}-an"
}

# Customer managed key that the Control Tower backup copies need (see ../kms.tf).
data "aws_kms_alias" "data_volume" {
  name = var.data_volume_key_alias
}

data "aws_sns_topic" "alerts" {
  name = var.alerts_topic_name
}
