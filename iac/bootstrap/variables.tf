variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "project" {
  type    = string
  default = "carta-studio-lab"
}

variable "state_key_prefixes" {
  type    = set(string)
  default = ["bootstrap", "artifacts", "audit", "dns", "dev", "prod"]
}

variable "budget_email" {
  type        = string
  description = "Email for AWS budget alerts"
}

variable "budget_usd" {
  type        = string
  description = "Monthly cost budget in USD"
}