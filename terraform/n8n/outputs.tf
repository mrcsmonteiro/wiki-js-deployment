output "n8n_instance_id" {
  description = "Instance ID of the n8n host (SSM: aws ssm start-session --target <id>)."
  value       = aws_instance.n8n.id
}

output "n8n_private_dns" {
  description = "Private DNS name of the n8n host (CloudFront VPC origin)."
  value       = aws_instance.n8n.private_dns
}

output "n8n_data_volume_id" {
  description = "Persistent data volume of the n8n host."
  value       = aws_ebs_volume.n8n_data.id
}

output "hooks_distribution_id" {
  description = "CloudFront distribution of the public webhook host."
  value       = aws_cloudfront_distribution.hooks.id
}

output "hooks_regex_pattern_set_name" {
  description = "WAF regex pattern set with the public webhook paths (the Wiki.js stack reads it by name)."
  value       = aws_wafv2_regex_pattern_set.hooks_paths.name
}
