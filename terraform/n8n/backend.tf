# Own state, separate from the Wiki.js stack (../): an n8n apply can never
# change the wiki's resources. Same bucket and settings as the wiki stack:
#   tofu init -backend-config=../backend-prod.hcl
terraform {
  backend "s3" {
    key = "wiki-js-deployment/aws/marcosms-prod/n8n/terraform.tfstate"
  }
}
