locals {
  deploy_environments = toset(["dev", "prod"])
}

data "aws_iam_policy_document" "deploy_ssm" {
  for_each = local.deploy_environments

  # Only hosts whose Environment tag matches (set by each root's default_tags).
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

output "deploy_ssm_policy_arns" {
  value = { for k, p in aws_iam_policy.deploy_ssm : k => p.arn }
}