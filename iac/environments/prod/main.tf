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
  secret_recovery_window_days = 30
  role_name_suffix            = "server"
}

locals {
  hostname = var.domain_name
}

module "host" {
  source = "../../modules/env-host"

  project                = var.project
  environment            = var.environment
  hostname               = local.hostname
  zone_id                = var.dns_zone_id
  create_dns_record      = var.create_dns_record
  instance_profile_name  = module.security.instance_profile_name
  availability_zone      = var.availability_zone
  vpc_cidr               = var.vpc_cidr
  subnet_cidr            = var.subnet_cidr
  instance_type          = var.instance_type
  root_volume_gb         = var.root_volume_gb
  redis_volume_gb        = var.redis_volume_gb
  termination_protection = true
  log_retention_days     = var.log_retention_days
  alert_email            = var.alert_email
  enable_cert_alarm      = var.enable_cert_alarm
}