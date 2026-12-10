variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "domain_name" {
  type    = string
  default = "cartastudio.me"
}

# Records this root owns besides the zone itself (email, verification, Clerk).
# Do NOT put the website A records for cartastudio.me / dev here: the prod and
# dev roots own those. Each record has exactly one Terraform owner.
variable "additional_records" {
  type = map(object({
    name    = string
    type    = string
    ttl     = optional(number, 300)
    records = list(string)
  }))
  default = {}
}