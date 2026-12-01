locals {
  default_tags = {
    ManagedBy   = "terraform"
    Repository  = "wiki-js-deployment"
    Stack       = "aws/marcosms-prod/n8n"
    Environment = "prod"
    Application = "n8n"
    Owner       = "marcos"
    CostCentre  = "personal"
  }
}

provider "aws" {
  region  = var.aws_region
  profile = var.aws_profile

  allowed_account_ids = [var.account_id]

  default_tags {
    tags = local.default_tags
  }
}
