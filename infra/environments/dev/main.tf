data "aws_caller_identity" "current" {}

locals {
  account_id          = data.aws_caller_identity.current.account_id
  release_bucket_name = "carta-releases-${local.account_id}-${var.aws_region}"
  ecr_repos           = ["carta-frontend", "carta-backend"]
  secret_names        = ["database-url", "openai-api-key", "clerk-secret-key"]
}

data "aws_ecr_repository" "app" {
  for_each = toset(local.ecr_repos)
  name     = each.key
}

# ---------- Secret containers (values are set out of band) ----------
resource "aws_secretsmanager_secret" "app" {
  for_each                = toset(local.secret_names)
  name                    = "carta/${var.environment}/${each.key}"
  recovery_window_in_days = 7
}

# ---------- EC2 role ----------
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
  name               = "carta-${var.environment}-ec2"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "ec2_app" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid       = "CloudWatchAgentMetrics"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["CWAgent"]
    }
  }

  statement {
    sid = "EcrPull"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchGetImage",
    ]
    resources = [for r in data.aws_ecr_repository.app : r.arn]
  }

  statement {
    sid       = "ReadOwnReleases"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["arn:aws:s3:::${local.release_bucket_name}/releases/${var.environment}/*"]
  }

  statement {
    sid       = "ListOwnReleases"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.release_bucket_name}"]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["releases/${var.environment}/*"]
    }
  }

  statement {
    sid       = "ReadOwnSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [for s in aws_secretsmanager_secret.app : s.arn]
  }

  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = ["arn:aws:logs:${var.aws_region}:${local.account_id}:log-group:/carta/${var.environment}/*:*"]
  }
}

resource "aws_iam_role_policy" "ec2_app" {
  name   = "carta-${var.environment}-app"
  role   = aws_iam_role.ec2.id
  policy = data.aws_iam_policy_document.ec2_app.json

}

resource "aws_iam_instance_profile" "ec2" {
  name = "carta-${var.environment}-ec2"
  role = aws_iam_role.ec2.name
}