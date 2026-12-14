variable "project" {
  type = string

  validation {
    condition     = can(regex("^[a-z0-9]+(-[a-z0-9]+)*$", var.project))
    error_message = "Project must contain lowercase letters, digits, and single hyphens."
  }
}

variable "environment" {
  type = string
}

variable "hostname" {
  type        = string
  description = "Public FQDN for this host, e.g. dev.cartastudio.me"
}

variable "zone_id" {
  type        = string
  description = "Existing Route 53 zone ID (owned by iac/dns)"
}

variable "create_dns_record" {
  type        = bool
  default     = true
  description = "Own the A record for this host. Keep false while another host still serves the name."
}

variable "instance_profile_name" {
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
  type = string
}

variable "root_volume_gb" {
  type    = number
  default = 30
}

variable "redis_volume_gb" {
  type    = number
  default = 10
}

variable "termination_protection" {
  type    = bool
  default = false
}

variable "log_group_names" {
  type    = set(string)
  default = ["proxy", "frontend", "backend", "redis", "deploy"]
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "alert_email" {
  type = string
}

variable "enable_cert_alarm" {
  type        = bool
  default     = false
  description = "Turn on only after the host publishes the certificate metric"
}