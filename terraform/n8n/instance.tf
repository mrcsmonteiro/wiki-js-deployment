# The n8n host: a stateless Packer image (packer/n8n) plus a separate encrypted
# data volume. An upgrade replaces the instance; the data volume, and with it the
# database and the Tailscale node identity, stays (prevent_destroy).

resource "aws_ebs_volume" "n8n_data" {
  availability_zone = aws_subnet.n8n.availability_zone
  size              = var.n8n_data_volume_size
  type              = "gp3"
  encrypted         = true
  kms_key_id        = data.aws_kms_alias.data_volume.target_key_arn

  tags = {
    Name                          = "${local.n8n_name}-data"
    aws-control-tower-backupdaily = "true"
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_instance" "n8n" {
  ami                         = var.n8n_ami_id
  instance_type               = var.n8n_instance_type
  subnet_id                   = aws_subnet.n8n.id
  vpc_security_group_ids      = [aws_security_group.n8n.id]
  iam_instance_profile        = aws_iam_instance_profile.n8n.name
  associate_public_ip_address = false
  disable_api_termination     = var.n8n_termination_protection
  # No key pair: shell access is SSM Session Manager only.

  credit_specification {
    cpu_credits = "standard"
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.n8n_root_volume_size
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "${local.n8n_name}-root" }
  }

  tags = { Name = local.n8n_name }

  # Upgrades replace the instance on purpose (tofu apply -replace), not on every
  # new AMI ID.
  lifecycle {
    ignore_changes = [ami]
  }

  # Outbound (SSM, Tailscale, image pulls) needs the NAT route before first boot.
  depends_on = [aws_route_table_association.n8n]
}

resource "aws_volume_attachment" "n8n_data" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.n8n_data.id
  instance_id = aws_instance.n8n.id

  stop_instance_before_detaching = true
}

# Public webhook base URL, read at boot by n8n-render-config. Not secret, but the
# host name stays out of this public repo (terraform.tfvars).
resource "aws_ssm_parameter" "webhook_url" {
  name        = "${var.n8n_ssm_prefix}/webhook-url"
  description = "n8n public webhook base URL (N8N_WEBHOOK_URL)"
  type        = "String"
  value       = "https://${var.n8n_webhook_host}/"
}
