output "opensearch_endpoint" {
  description = "The endpoint of the OpenSearch domain"
  value       = aws_instance.opensearch.private_ip
}

output "shared_alb_dns_name" {
  description = "The DNS name of the load balancer shared by every public service"
  value       = aws_alb.shared_alb.dns_name
}
