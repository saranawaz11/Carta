output "instance_profile_name" {
  value = module.security.instance_profile_name
}

output "role_arn" {
  value = module.security.role_arn
}

output "secret_arns" {
  value = module.security.secret_arns
}