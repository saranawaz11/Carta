output "release_bucket_name" {
  value = aws_s3_bucket.releases.id
}

output "release_bucket_arn" {
  value = aws_s3_bucket.releases.arn
}

output "ansible_transfer_bucket_name" {
  value = aws_s3_bucket.ansible_transfer.id
}

output "ansible_transfer_bucket_arn" {
  value = aws_s3_bucket.ansible_transfer.arn
}

output "ecr_repository_urls" {
  value = { for k, r in aws_ecr_repository.this : k => r.repository_url }
}

output "deployer_policy_arn" {
  value = aws_iam_policy.deployer.arn
}

output "ansible_controller_policy_arns" {
  value = { for k, p in aws_iam_policy.ansible_controller : k => p.arn }
}