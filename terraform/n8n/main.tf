# n8n, isolated from the Wiki.js host (tracker 09.019).
#
# Its own private subnet, security group, IAM role and SSM path. Nothing here is
# shared with the wiki except the VPC, the NAT instance (outbound only), the S3
# gateway endpoint and the backup bucket (n8n may only PUT under n8n/).
#
# Own state (see backend.tf); shared pieces are looked up in shared.tf.
#
# This file is the foundation only: no instance yet. The host, its data volume,
# the VPC origin, the edge (CloudFront, WAF) and the alarms come in later steps.

locals {
  n8n_name = "n8n-prod"
}

# --- Network ----------------------------------------------------------------------

resource "aws_subnet" "n8n" {
  vpc_id                  = data.aws_vpc.main.id
  cidr_block              = var.n8n_subnet_cidr_block
  availability_zone       = data.aws_subnet.wiki_private.availability_zone
  map_public_ip_on_launch = false

  tags = { Name = "${local.n8n_name}-private-subnet" }
}

# Same route table as the wiki's private subnet: default route through the NAT
# instance (managed by the fck-nat module) and the free S3 gateway endpoint.
resource "aws_route_table_association" "n8n" {
  subnet_id      = aws_subnet.n8n.id
  route_table_id = data.aws_route_table.private.id
}

resource "aws_security_group" "n8n" {
  name        = "${local.n8n_name}-sg"
  description = "n8n host: HTTP from CloudFront only (VPC origin), no other inbound"
  vpc_id      = data.aws_vpc.main.id

  tags = { Name = "${local.n8n_name}-sg" }
}

# CloudFront's origin-facing prefix list (counts as 55 rules in the group).
# Tailscale needs no inbound rule: it connects outbound through the NAT.
resource "aws_vpc_security_group_ingress_rule" "n8n_http_cloudfront" {
  security_group_id = aws_security_group.n8n.id
  description       = "HTTP from CloudFront (VPC origin)"
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront_origin_facing.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_egress_rule" "n8n_all" {
  security_group_id = aws_security_group.n8n.id
  description       = "Outbound through the NAT instance and the S3 endpoint"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# --- IAM ----------------------------------------------------------------------------

resource "aws_iam_role" "n8n" {
  name        = "${local.n8n_name}-ec2-role"
  description = "n8n host: SSM, CloudWatch agent, its own SSM path, backup uploads under n8n/"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action    = "sts:AssumeRole"
        Effect    = "Allow"
        Principal = { Service = "ec2.amazonaws.com" }
      },
    ]
  })
}

resource "aws_iam_instance_profile" "n8n" {
  name = "${local.n8n_name}-ec2-profile"
  role = aws_iam_role.n8n.name
}

resource "aws_iam_role_policy_attachment" "n8n_ssm_core" {
  role       = aws_iam_role.n8n.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "n8n_cloudwatch_agent" {
  role       = aws_iam_role.n8n.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

# Read-only access to n8n's own parameters. SecureStrings use the AWS managed
# aws/ssm key, whose policy already allows decryption through SSM in this
# account, so no KMS statement is needed (same as the wiki).
resource "aws_iam_role_policy" "n8n_ssm_read" {
  name = "n8n-ssm-read"
  role = aws_iam_role.n8n.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadN8nParameters"
        Effect = "Allow"
        Action = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
        # GetParametersByPath is authorised on the path itself, the others on each parameter.
        Resource = [
          "arn:aws:ssm:${var.aws_region}:${var.account_id}:parameter${var.n8n_ssm_prefix}",
          "arn:aws:ssm:${var.aws_region}:${var.account_id}:parameter${var.n8n_ssm_prefix}/*",
        ]
      },
    ]
  })
}

# Upload-only, like the wiki: a compromised host cannot read or delete backups.
resource "aws_iam_role_policy" "n8n_backups_upload" {
  name = "n8n-backups-upload"
  role = aws_iam_role.n8n.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "UploadN8nBackupsOnly"
        Effect   = "Allow"
        Action   = "s3:PutObject"
        Resource = "${data.aws_s3_bucket.backups.arn}/n8n/*"
      },
    ]
  })
}
