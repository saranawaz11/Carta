resource "aws_route53_zone" "main" {
  name = "cartastudio.me"

  lifecycle { prevent_destroy = true }
}