output "role_arn" {
  value = aws_iam_role.ec2.arn
}

output "instance_profile_name" {
  value = aws_iam_instance_profile.ec2.name
}

output "secret_arns" {
  value = { for k, s in aws_secretsmanager_secret.this : k => s.arn }
}