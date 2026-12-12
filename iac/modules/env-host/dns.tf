# This root owns this one record. No allow_overwrite on purpose: an existing
# record makes the apply fail instead of being silently replaced.
resource "aws_route53_record" "host" {
  count = var.create_dns_record ? 1 : 0

  zone_id = var.zone_id
  name    = var.hostname
  type    = "A"
  ttl     = 60
  records = [aws_eip.host.public_ip]
}