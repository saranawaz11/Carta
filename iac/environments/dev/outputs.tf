output "instance_profile_name" {
  value = module.security.instance_profile_name
}

output "role_arn" {
  value = module.security.role_arn
}

output "secret_arns" {
  value = module.security.secret_arns
}

output "instance_id" {
  value = module.host.instance_id
}

output "public_ip" {
  value = module.host.public_ip
}

output "hostname" {
  value = module.host.hostname
}

output "log_group_names" {
  value = module.host.log_group_names
}