output "instance_profile_name" { value = aws_iam_instance_profile.ec2.name }
output "secret_arns" { value = { for k, s in aws_secretsmanager_secret.app : k => s.arn } }
output "ecr_repo_arns" { value = { for k, r in data.aws_ecr_repository.app : k => r.arn } }

output "instance_id" { value = aws_instance.host.id }
output "public_ip" { value = aws_eip.host.public_ip }