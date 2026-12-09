data "aws_caller_identity" "me" {}

locals {
  project = "carta"
}

output "account_id" {
  value = data.aws_caller_identity.me.account_id
}