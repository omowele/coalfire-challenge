# One-time OIDC provider and read-only role for the GitHub Actions pipeline.

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.region
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "github_repo" {
  description = "owner/name of the repository allowed to assume the role"
  type        = string
  default     = "omowele/coalfire-sre-challenge"
}

variable "github_repo_immutable" {
  description = "Immutable-ID form of the repo in the OIDC sub claim (owner@id/name@id); GitHub uses it when immutable subjects are on"
  type        = string
  default     = "omowele@93288411/coalfire-sre-challenge@1485402670"
}

variable "role_name" {
  type    = string
  default = "github-actions-terraform-plan"
}

resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1", "1c58a3a8518e8759bf075b76b750d4f2df264fcd"]
}

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:*", "repo:${var.github_repo_immutable}:*"]
    }
  }
}

resource "aws_iam_role" "plan" {
  name                 = var.role_name
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "read_only" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

output "role_arn" {
  description = "Store this as the repository variable AWS_ROLE_ARN"
  value       = aws_iam_role.plan.arn
}