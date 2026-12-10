# -----------------------------------
# One-time migration to 12-pillarbox-monitoring-shared
# -----------------------------------
#
# The bastion and the VPC endpoints are now owned by 12-pillarbox-monitoring-shared.
# The removed blocks drop them from this state without destroying them.
#
# Delete this file once `terraform apply` has run in both the dev and prod workspaces.

removed {
  from = aws_key_pair.bastion_key
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_security_group.bastion_sg
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_instance.bastion
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_security_group.vpc_endpoints_sg
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_vpc_endpoint.ecr_api
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_vpc_endpoint.ecr_dkr
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_vpc_endpoint.cloudwatch_logs
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_vpc_endpoint.s3
  lifecycle {
    destroy = false
  }
}

# -----------------------------------
# One-time migration to the shared load balancer
# -----------------------------------
#
# The dispatch load balancer became the shared one (alb.tf): these blocks keep
# it instead of replacing it. Delete them with the rest of this file.

moved {
  from = aws_security_group.dispatch_alb_sg
  to   = aws_security_group.shared_alb_sg
}

moved {
  from = aws_alb.dispatch_alb
  to   = aws_alb.shared_alb
}

moved {
  from = aws_alb_listener.dispatch_http_listener
  to   = aws_alb_listener.shared_http_listener
}

moved {
  from = aws_alb_listener.dispatch_listener
  to   = aws_alb_listener.shared_https_listener
}
