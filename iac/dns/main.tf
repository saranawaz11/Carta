resource "aws_route53_zone" "this" {
  name          = var.domain_name
  comment       = "Public zone for ${var.domain_name} (Terraform: iac/dns)"
  force_destroy = false

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_route53_record" "additional" {
  for_each = var.additional_records

  zone_id = aws_route53_zone.this.zone_id
  name    = each.value.name
  type    = each.value.type
  ttl     = each.value.ttl
  records = each.value.records
}