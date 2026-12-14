variable "aws_region" {
  type = string
}

variable "project" {
  type = string
}

variable "environment" {
  type = string
}

variable "availability_zone" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "subnet_cidr" {
  type = string
}

variable "instance_type" {
  type    = string
  default = "t3.medium"
}

variable "root_volume_gb" {
  type = number
}

variable "redis_volume_gb" {
  type = number
}

variable "domain_name" {
  type = string
}

variable "dns_zone_id" {
  type = string
}

variable "create_dns_record" {
  type = bool
}

variable "alert_email" {
  type = string
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "enable_cert_alarm" {
  type        = bool
  default     = true
  description = "Disable temporarily until the host publishes the certificate metric"
}