variable "project" {
  type = string

  validation {
    condition     = can(regex("^[a-z0-9]+(-[a-z0-9]+)*$", var.project))
    error_message = "Project must contain lowercase letters, digits, and single hyphens."
  }
}

variable "environment" {
  type = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "role_name_suffix" {
  type    = string
  default = "ec2"
}

variable "ecr_repository_arns" {
  type = list(string)
}

variable "release_bucket_arn" {
  type = string
}

variable "secret_names" {
  type    = set(string)
  default = ["database-url", "openai-api-key", "clerk-secret-key"]
}

variable "secret_recovery_window_days" {
  type    = number
  default = 7
}