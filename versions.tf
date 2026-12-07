terraform {
  required_version = ">= 1.10"

  # The bucket name is passed at init: -backend-config="bucket=<name>"
  backend "s3" {
    key          = "coalfire-challenge/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = var.name
      ManagedBy = "terraform"
    }
  }
}