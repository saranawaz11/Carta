data "aws_caller_identity" "current" {}

# Created by iac/artifacts. This root only looks them up.
data "aws_s3_bucket" "releases" {
  bucket = "${var.project}-releases-${data.aws_caller_identity.current.account_id}-${var.aws_region}"
}

data "aws_ecr_repository" "images" {
  for_each = toset(["frontend", "backend"])
  name     = "${var.project}-${each.key}"
}

module "security" {
  source = "../../modules/env-security"

  project                     = var.project
  environment                 = var.environment
  ecr_repository_arns         = [for r in data.aws_ecr_repository.images : r.arn]
  release_bucket_arn          = data.aws_s3_bucket.releases.arn
  secret_recovery_window_days = 7
  role_name_suffix            = "host"
}

