data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  name      = "${var.project}-${var.environment}"
  role_name = "${var.project}-${var.environment}-${var.role_name_suffix}"
  app_name  = trimsuffix(var.project, "-studio")
}

# ---- Secret containers only. Values are added out of band (never in Terraform).
resource "aws_secretsmanager_secret" "this" {
  for_each                = var.secret_names
  name                    = "${var.project}/${var.environment}/${each.key}"
  description             = "${each.key} for ${var.project} ${var.environment} (value set out of band)"
  recovery_window_in_days = var.secret_recovery_window_days
}

# ---- EC2 role + instance profile
data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}
resource "aws_iam_role" "ec2" {
  name               = local.role_name
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "ec2_runtime" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "EcrPull"
    actions = [
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchCheckLayerAvailability",
    ]
    resources = var.ecr_repository_arns
  }

  statement {
    sid       = "ReadOwnReleaseManifests"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${var.release_bucket_arn}/releases/${var.environment}/*"]
  }

  statement {
    sid       = "ListOwnReleasePrefix"
    actions   = ["s3:ListBucket"]
    resources = [var.release_bucket_arn]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["releases/${var.environment}/*"]
    }
  }

  statement {
    sid       = "ReadOwnSecrets"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [for s in aws_secretsmanager_secret.this : s.arn]
  }

  statement {
    sid     = "WriteOwnLogs"
    actions = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = [
      "arn:aws:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:log-group:/${var.project}/${var.environment}/*:*"
    ]
  }

  statement {
    sid       = "PublishHostMetrics"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["${upper(substr(local.app_name, 0, 1))}${substr(local.app_name, 1, -1)}/Host", "CWAgent"]
    }
  }

  statement {
    sid       = "ReadHostMetadataForMetrics"
    actions   = ["ec2:DescribeTags", "ec2:DescribeVolumes"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "ec2_runtime" {
  name   = "${local.name}-runtime"
  role   = aws_iam_role.ec2.id
  policy = data.aws_iam_policy_document.ec2_runtime.json
}


resource "aws_iam_instance_profile" "ec2" {
  name = local.role_name
  role = aws_iam_role.ec2.name
}