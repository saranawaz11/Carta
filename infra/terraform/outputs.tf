output "public_ip" {
  description = "Elastic IP of the Carta server."
  value       = aws_eip.carta.public_ip
}

output "app_url" {
  description = "HTTPS URL of the application (self-signed certificate)."
  value       = "https://${aws_eip.carta.public_ip}"
}
