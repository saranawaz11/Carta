# Used by YOU (or CI later), never by the EC2 hosts. Not attached to anyone yet.
data "aws_iam_policy_document" "deployer" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "EcrPushPull"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:DescribeImages",
    ]
    resources = [for r in aws_ecr_repository.this : r.arn]
  }

  statement {
    sid       = "ReleaseManifests"
    actions   = ["s3:PutObject", "s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.releases.arn}/releases/*"]
  }

  statement {
    sid       = "ListReleaseBucket"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.releases.arn]
  }
}

resource "aws_iam_policy" "deployer" {
  name        = "${var.project}-deployer"
  description = "Push images to ECR and publish release manifests (operator/CI only)"
  policy      = data.aws_iam_policy_document.deployer.json
}