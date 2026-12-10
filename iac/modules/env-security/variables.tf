variable "project" {
  type = string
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