data "aws_caller_identity" "current" {}

locals {
  release_bucket_name = "carta-releases-${data.aws_caller_identity.current.account_id}-${var.aws_region}"
  ecr_repos           = toset(["carta-frontend", "carta-backend"])
}

# ---------- Release bucket ----------
resource "aws_s3_bucket" "releases" {
  bucket = local.release_bucket_name
  lifecycle { prevent_destroy = true }
}

resource "aws_s3_bucket_ownership_controls" "releases" {
  bucket = aws_s3_bucket.releases.id
  rule { object_ownership = "BucketOwnerEnforced" }
}

resource "aws_s3_bucket_public_access_block" "releases" {
  bucket                  = aws_s3_bucket.releases.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "releases" {
  bucket = aws_s3_bucket.releases.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "releases" {
  bucket = aws_s3_bucket.releases.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "releases" {
  bucket = aws_s3_bucket.releases.id

  rule {
    id     = "general"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration { noncurrent_days = 365 }
    abort_incomplete_multipart_upload { days_after_initiation = 7 }
  }

  # Lets us run the immutability self-test without leaving junk behind
  rule {
    id     = "selftest-cleanup"
    status = "Enabled"
    filter { prefix = "releases/_selftest/" }
    expiration { days = 1 }
    noncurrent_version_expiration { noncurrent_days = 1 }
  }

  depends_on = [aws_s3_bucket_versioning.releases]
}

data "aws_iam_policy_document" "releases" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.releases.arn, "${aws_s3_bucket.releases.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Write-once: every manifest upload must be a conditional create
  statement {
    sid       = "RequireConditionalCreate"
    effect    = "Deny"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.releases.arn}/releases/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "StringNotEquals"
      variable = "s3:if-none-match"
      values   = ["*"]
    }
  }

  # Nobody can delete release manifests (lifecycle rules still work)
  statement {
    sid       = "DenyReleaseDeletes"
    effect    = "Deny"
    actions   = ["s3:DeleteObject", "s3:DeleteObjectVersion"]
    resources = ["${aws_s3_bucket.releases.arn}/releases/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}

resource "aws_s3_bucket_policy" "releases" {
  bucket     = aws_s3_bucket.releases.id
  policy     = data.aws_iam_policy_document.releases.json
  depends_on = [aws_s3_bucket_public_access_block.releases]
}

# ---------- ECR ----------
resource "aws_ecr_repository" "app" {
  for_each             = local.ecr_repos
  name                 = each.key
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration { scan_on_push = true }
  encryption_configuration { encryption_type = "AES256" }

  lifecycle { prevent_destroy = true }
}

# Only untagged leftovers expire; every tagged (releasable) image is kept
resource "aws_ecr_lifecycle_policy" "app" {
  for_each   = aws_ecr_repository.app
  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Expire untagged images after 14 days"
      selection = {
        tagStatus   = "untagged"
        countType   = "sinceImagePushed"
        countUnit   = "days"
        countNumber = 14
      }
      action = { type = "expire" }
    }]
  })
}