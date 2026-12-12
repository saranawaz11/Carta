output "instance_id" {
  value = aws_instance.host.id
}

output "public_ip" {
  value = aws_eip.host.public_ip
}

output "hostname" {
  value = var.hostname
}

output "security_group_id" {
  value = aws_security_group.host.id
}

output "redis_volume_id" {
  value = aws_ebs_volume.redis.id
}

output "alerts_topic_arn" {
  value = aws_sns_topic.alerts.arn
}

output "log_group_names" {
  value = [for g in aws_cloudwatch_log_group.app : g.name]
}