# One-time setup for the GitHub Actions pipeline: OIDC provider, plan and apply roles, state bucket.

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

variable "github_repos" {
  description = "Repositories allowed to assume the role, as they appear in the OIDC sub claim: owner/name, plus owner@id/name@id when immutable subjects are on"
  type        = list(string)
  default = [
    "omowele/coalfire-challenge",
    "omowele@93288411/coalfire-challenge@1486575059",
    "omowele/coalfire-sre-challenge",
    "omowele@93288411/coalfire-sre-challenge@1485402670",
  ]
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
      values   = [for repo in var.github_repos : "repo:${repo}:*"]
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

variable "apply_subjects" {
  description = "OIDC sub claims allowed to apply: only jobs in the approval-gated environment"
  type        = list(string)
  default = [
    "repo:omowele/coalfire-challenge:environment:production",
    "repo:omowele@93288411/coalfire-challenge@1486575059:environment:production",
  ]
}

variable "name" {
  description = "Must match var.name in the root module; limits the IAM resources the apply role can manage"
  type        = string
  default     = "sre-challenge"
}

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "apply_trust" {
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
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = var.apply_subjects
    }
  }
}

resource "aws_iam_role" "apply" {
  name                 = "github-actions-terraform-apply"
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  max_session_duration = 3600
}

# Everything except IAM, which is granted narrowly below
resource "aws_iam_role_policy_attachment" "apply_power_user" {
  role       = aws_iam_role.apply.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

locals {
  instance_role    = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.name}-instance"
  instance_profile = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:instance-profile/${var.name}-instance"
}

data "aws_iam_policy_document" "apply_iam" {
  statement {
    actions = [
      "iam:GetRole", "iam:CreateRole", "iam:DeleteRole", "iam:UpdateRole", "iam:UpdateAssumeRolePolicy",
      "iam:TagRole", "iam:UntagRole", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole", "iam:PassRole",
    ]
    resources = [local.instance_role]
  }
  statement {
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = [local.instance_role]
    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values   = ["arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"]
    }
  }
  statement {
    actions = [
      "iam:GetInstanceProfile", "iam:CreateInstanceProfile", "iam:DeleteInstanceProfile",
      "iam:AddRoleToInstanceProfile", "iam:RemoveRoleFromInstanceProfile",
      "iam:TagInstanceProfile", "iam:UntagInstanceProfile",
    ]
    resources = [local.instance_profile]
  }
}

resource "aws_iam_role_policy" "apply_iam" {
  name   = "instance-iam"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_iam.json
}

resource "aws_s3_bucket" "state" {
  bucket = "${var.name}-tfstate-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "apply_role_arn" {
  description = "Store this as AWS_APPLY_ROLE_ARN on the production environment"
  value       = aws_iam_role.apply.arn
}

output "state_bucket" {
  description = "Store this as the repository variable TF_STATE_BUCKET"
  value       = aws_s3_bucket.state.bucket
}

output "role_arn" {
  description = "Store this as the repository variable AWS_ROLE_ARN"
  value       = aws_iam_role.plan.arn
}