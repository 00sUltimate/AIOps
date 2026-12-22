output "private_ip" {
  description = "Private IPv4 address of the host, available once it reports ready"
  value       = aws_instance.this.private_ip

  depends_on = [terraform_data.ready]
}
