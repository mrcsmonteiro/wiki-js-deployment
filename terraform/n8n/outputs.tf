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
