output "release_bucket_name" { value = aws_s3_bucket.releases.id }
output "ecr_repository_urls" { value = { for k, r in aws_ecr_repository.app : k => r.repository_url } }