output "state_bucket_name" {
  value = aws_s3_bucket.tfstate.id
}

output "state_bucket_arn" {
  value = aws_s3_bucket.tfstate.arn
}

output "aws_region" {
  value = var.aws_region
}

output "state_access_policy_arns" {
  value = { for k, p in aws_iam_policy.state_access : k => p.arn }
}