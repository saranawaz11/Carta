locals {
  deploy_environments = toset(["dev", "prod"])
}

data "aws_iam_policy_document" "deploy_ssm" {
  for_each = local.deploy_environments

  # Only hosts whose Environment tag matches.
  statement {
    sid       = "RunDeployerOnOwnEnvironmentHost"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ec2:${var.aws_region}:${local.account_id}:instance/*"]

    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Environment"
      values   = [each.key]
    }
  }

  statement {
    sid       = "UseRunShellScriptDocument"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ssm:${var.aws_region}::document/AWS-RunShellScript"]
  }

  statement {
    sid = "ReadCommandResults"
    actions = [
      "ssm:GetCommandInvocation",
      "ssm:ListCommandInvocations",
      "ssm:ListCommands",
      "ssm:DescribeInstanceInformation",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "deploy_ssm" {
  for_each = local.deploy_environments

  name        = "${var.project}-deploy-ssm-${each.key}"
  description = "Run deploy commands through SSM on ${each.key} hosts only (operator/CI, not EC2)"
  policy      = data.aws_iam_policy_document.deploy_ssm[each.key].json
}

data "aws_iam_policy_document" "ansible_controller" {
  for_each = local.deploy_environments

  statement {
    sid = "DiscoverManagedHostsAndVolumes"
    actions = [
      "ec2:DescribeInstances",
      "ec2:DescribeTags",
      "ec2:DescribeVolumes",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "StartOwnEnvironmentSession"
    actions   = ["ssm:StartSession"]
    resources = ["arn:aws:ec2:${var.aws_region}:${local.account_id}:instance/*"]

    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Environment"
      values   = [each.key]
    }
  }

  statement {
    sid       = "UseStandardSessionDocument"
    actions   = ["ssm:StartSession"]
    resources = ["arn:aws:ssm:${var.aws_region}::document/SSM-SessionManagerRunShell"]
  }

  statement {
    sid = "ManageOwnSessions"
    actions = [
      "ssm:ResumeSession",
      "ssm:TerminateSession",
      "ssm:DescribeSessions",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "UseTransferBucket"
    actions   = ["s3:GetBucketLocation", "s3:ListBucket"]
    resources = [aws_s3_bucket.ansible_transfer.arn]
  }

  statement {
    sid = "TransferAnsibleModules"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
    ]
    resources = ["${aws_s3_bucket.ansible_transfer.arn}/*"]
  }
}

resource "aws_iam_policy" "ansible_controller" {
  for_each = local.deploy_environments

  name        = "${var.project}-ansible-controller-${each.key}"
  description = "Operate Ansible over SSM on ${each.key} hosts only"
  policy      = data.aws_iam_policy_document.ansible_controller[each.key].json
}

output "deploy_ssm_policy_arns" {
  value = { for k, p in aws_iam_policy.deploy_ssm : k => p.arn }
}