# The whole objects let env tests inspect routing: Terraform 1.9 validate rejects module-level runs with configuration_aliases.
output "distribution" {
  description = "CloudFront distribution serving the web bundle"
  value       = aws_cloudfront_distribution.web
}

output "origin_access_control_id" {
  description = "OAC that signs S3 origin requests"
  value       = aws_cloudfront_origin_access_control.web.id
}

output "bucket_policy" {
  description = "Bucket policy JSON granting the distribution read access"
  value       = aws_s3_bucket_policy.web.policy
}

output "certificate_domain" {
  description = "Primary domain of the ACM certificate that was looked up"
  value       = data.aws_acm_certificate.web.domain
}

output "dns_records" {
  description = "Route 53 alias records pointing at the distribution, keyed by type"
  value       = { for type, record in aws_route53_record.web : type => record.name }
}
