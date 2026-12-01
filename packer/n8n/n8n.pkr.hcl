# n8n host image (tracker 09.019): Ubuntu 24.04 arm64 + Docker + nginx +
# Tailscale + the n8n compose project. Kept apart from the Wiki.js template:
# Packer loads every *.pkr.hcl in a directory, so this has its own.
#
# The image is stateless. Data (Docker data-root, Tailscale state, backups)
# lives on a separate EBS volume mounted at /data; secrets come from SSM
# Parameter Store at boot. No node key or secret is baked in.
#
# Usage (from the repo root, with an AWS session for the workload account):
#   packer init packer/n8n
#   packer build -var-file=packer/n8n/n8n.pkrvars.hcl packer/n8n

packer {
  required_version = ">= 1.16.0"

  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = "= 1.8.3"
    }
    ansible = {
      source  = "github.com/hashicorp/ansible"
      version = "= 1.1.6"
    }
  }
}

variable "aws_profile" {
  description = "Named AWS CLI profile for the workload account."
  type        = string
  default     = "marcosms-prod-admin"
}

variable "aws_region" {
  description = "Region to build the image in."
  type        = string
  default     = "ap-southeast-2"
}

variable "instance_type" {
  description = "Build instance type. Must be arm64 (Graviton)."
  type        = string
  default     = "t4g.small"
}

variable "root_volume_size" {
  description = "Root volume size in GiB of the AMI. Pulled images live on the root disk (containerd image store); Terraform launches the host with a larger root volume."
  type        = number
  default     = 10
}

variable "subnet_name_tag" {
  description = "Name tag of the public subnet to build in (Wiki.js stack, terraform/network.tf)."
  type        = string
  default     = "wiki-js-prod-public-subnet"
}

variable "ami_name_prefix" {
  description = "Image name prefix."
  type        = string
  default     = "n8n-prod"
}

variable "n8n_image" {
  description = "n8n container image, pinned by tag and digest (n8n.pkrvars.hcl)."
  type        = string
}

variable "n8n_runners_image" {
  description = "Task runners image, same version as n8n, pinned by tag and digest (n8n.pkrvars.hcl)."
  type        = string
}

variable "n8n_postgres_image" {
  description = "PostgreSQL image for n8n's own database, pinned by tag and digest (n8n.pkrvars.hcl)."
  type        = string
}

variable "n8n_mem_limit" {
  description = "Memory limit of the n8n container."
  type        = string
  default     = "900m"
}

variable "n8n_runners_mem_limit" {
  description = "Memory limit of the runners container."
  type        = string
  default     = "512m"
}

variable "n8n_postgres_mem_limit" {
  description = "Memory limit of the PostgreSQL container."
  type        = string
  default     = "384m"
}

locals {
  ami_name = "${var.ami_name_prefix}-${formatdate("YYYYMMDD-hhmm", timestamp())}"

  # Tagging standard, with ManagedBy = packer.
  common_tags = {
    Application = "n8n"
    CostCentre  = "personal"
    Environment = "prod"
    ManagedBy   = "packer"
    Owner       = "marcos"
    Repository  = "wiki-js-deployment"
    Stack       = "packer/n8n"
  }
}

source "amazon-ebs" "n8n" {
  profile       = var.aws_profile
  region        = var.aws_region
  instance_type = var.instance_type

  ami_name        = local.ami_name
  ami_description = "n8n host: Ubuntu 24.04 arm64, Docker, nginx, Tailscale, n8n compose (stateless)"

  # Latest Ubuntu 24.04 arm64 image published by Canonical.
  source_ami_filter {
    filters = {
      name                = "ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-arm64-server-*"
      architecture        = "arm64"
      root-device-type    = "ebs"
      virtualization-type = "hvm"
    }
    owners      = ["099720109477"] # Canonical
    most_recent = true
  }

  subnet_filter {
    filters = {
      "tag:Name" = var.subnet_name_tag
    }
    most_free = true
  }
  associate_public_ip_address = true

  # SSH only from the public IP of the machine running Packer, via a temporary SG.
  ssh_username                              = "ubuntu"
  temporary_security_group_source_public_ip = true

  # IMDSv2 only, on the build instance and on instances launched from the image.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  imds_support = "v2.0"

  ena_support  = true
  encrypt_boot = true

  launch_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = var.root_volume_size
    volume_type           = "gp3"
    delete_on_termination = true
  }

  run_tags        = merge(local.common_tags, { Name = "packer-build-n8n" })
  run_volume_tags = merge(local.common_tags, { Name = "packer-build-n8n" })

  tags = merge(local.common_tags, {
    Name          = local.ami_name
    SourceAMI     = "{{ .SourceAMI }}"
    SourceAMIName = "{{ .SourceAMIName }}"
    N8nImage      = var.n8n_image
  })
  snapshot_tags = merge(local.common_tags, { Name = local.ami_name })
}

build {
  sources = ["source.amazon-ebs.n8n"]

  provisioner "ansible" {
    playbook_file = "${path.root}/../../ansible/n8n-image.yml"
    user          = "ubuntu"
    use_proxy     = false

    extra_arguments = [
      "--extra-vars",
      jsonencode({
        n8n_image              = var.n8n_image
        n8n_runners_image      = var.n8n_runners_image
        n8n_postgres_image     = var.n8n_postgres_image
        n8n_mem_limit          = var.n8n_mem_limit
        n8n_runners_mem_limit  = var.n8n_runners_mem_limit
        n8n_postgres_mem_limit = var.n8n_postgres_mem_limit
      }),
    ]

    ansible_env_vars = ["ANSIBLE_HOST_KEY_CHECKING=False"]
  }

  # Leave nothing instance-specific behind: cloud-init state, machine-id, the
  # build's temporary SSH key, the apt cache, and any Tailscale state.
  provisioner "shell" {
    inline = [
      "sudo apt-get clean",
      "sudo rm -rf /var/lib/tailscale",
      "sudo cloud-init clean --logs --machine-id",
      "sudo rm -f /root/.ssh/authorized_keys /home/ubuntu/.ssh/authorized_keys",
    ]
  }

  post-processor "manifest" {
    output     = "${path.root}/manifest.json"
    strip_path = true
  }
}
