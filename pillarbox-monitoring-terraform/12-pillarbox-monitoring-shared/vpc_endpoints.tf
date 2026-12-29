# -----------------------------------
# AWS VPC Endpoints Setup
# -----------------------------------

# No interface endpoints: every workload has a public IP and reaches ECR,
# CloudWatch Logs and SSM through the internet gateway, over TLS and signed with
# its IAM role. Interface endpoints are billed per AZ and per hour.

# VPC Endpoint for S3: gateway endpoints are free
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = data.aws_vpc.main_vpc.id
  service_name      = "com.amazonaws.${data.aws_region.current.name}.s3"
  vpc_endpoint_type = "Gateway"

  route_table_ids = data.aws_route_tables.private_route_tables.ids

  tags = {
    Name = "vpc-s3-endpoint"
  }
}
