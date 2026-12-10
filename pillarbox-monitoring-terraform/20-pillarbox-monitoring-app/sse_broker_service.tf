# -----------------------------------
# Target Group for Dispatch
# -----------------------------------

## Target Group for dispatch service to route traffic to ECS tasks

resource "aws_alb_target_group" "dispatch_alb_tg" {
  name        = "dispatch-alb-tg"
  port        = 8080
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = data.aws_vpc.main_vpc.id

  # Health check configuration for the target group
  health_check {
    healthy_threshold   = 3
    unhealthy_threshold = 3
    timeout             = 10
    interval            = 30
    protocol            = "HTTP"
    matcher             = "200"
    path                = "/health"
  }

  tags = {
    Name = "dispatch-alb-tg"
  }
}

# -----------------------------------
# ACM Certificate for Dispatch
# -----------------------------------

# ACM Certificate for dispatch service, validated via DNS
resource "aws_acm_certificate" "dispatch_certificate" {
  domain_name       = local.dispatch.domain_name
  validation_method = "DNS"

  tags = {
    Name = "dispatch-acm-cert"
  }
}

# -----------------------------------
# Route 53 DNS Records for Dispatch ALB
# -----------------------------------

# DNS record for dispatch ALB
resource "aws_route53_record" "dispatch_alb_dns" {
  provider = aws.prod
  zone_id  = data.aws_route53_zone.main_zone.zone_id
  name     = local.dispatch.domain_name
  type     = "A"

  alias {
    name                   = aws_alb.shared_alb.dns_name
    zone_id                = aws_alb.shared_alb.zone_id
    evaluate_target_health = true
  }
}

# DNS record for ACM certificate validation
resource "aws_route53_record" "dispatch_cert_validation" {
  provider = aws.prod
  for_each = {
    for dvo in aws_acm_certificate.dispatch_certificate.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      record = dvo.resource_record_value
      type   = dvo.resource_record_type
    }
  }

  allow_overwrite = true
  name            = each.value.name
  records         = [each.value.record]
  ttl             = 300
  type            = each.value.type
  zone_id         = data.aws_route53_zone.main_zone.zone_id
}

# -----------------------------------
# Shared ALB Rule for Dispatch
# -----------------------------------

# Listener Rule to forward requests to the API
resource "aws_alb_listener_rule" "allow_api_rule" {
  listener_arn = aws_alb_listener.shared_https_listener.arn
  priority     = 100

  action {
    type             = "forward"
    target_group_arn = aws_alb_target_group.dispatch_alb_tg.arn
  }

  condition {
    host_header {
      values = [local.dispatch.domain_name]
    }
  }

  condition {
    path_pattern {
      values = ["/api/*"]
    }
  }

  tags = {
    Name = "dispatch-https-allow-api-rule"
  }
}

# -----------------------------------
# Security Group for Dispatch ECS Tasks
# -----------------------------------

## Security Group for dispatch ECS tasks to allow access from ALB

resource "aws_security_group" "dispatch_task_sg" {
  name   = "dispatch-sg"
  vpc_id = data.aws_vpc.main_vpc.id

  # Allow HTTP access from ALB and transfer service
  ingress {
    description = "Allow HTTP access from ALB and transfer service"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = [data.aws_vpc.main_vpc.cidr_block]
  }

  # Allow all outbound traffic
  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "dispatch-sg"
  }
}

# -----------------------------------
# CloudWatch Log Group for Dispatch
# -----------------------------------

resource "aws_cloudwatch_log_group" "dispatch_log_group" {
  name              = "/ecs/pillarbox-event-dispatcher"
  retention_in_days = 7

  tags = {
    Name = "dispatch-log-group"
  }
}

# -----------------------------------
# ECS Task Definition for Dispatch
# -----------------------------------

resource "aws_ecs_task_definition" "dispatch_task" {
  family                   = "pillarbox-event-dispatcher"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = local.dispatch.task.cpu
  memory                   = local.dispatch.task.memory
  execution_role_arn       = aws_iam_role.ecs_task_execution_role.arn
  task_role_arn            = aws_iam_role.ecs_task_role.arn

  # Graviton is about 20% cheaper than x86 on Fargate: the image must be published for linux/arm64
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  # Container definition for the dispatch service
  container_definitions = jsonencode([
    {
      name                   = "pillarbox-event-dispatcher"
      image                  = "${local.ecr_repository}/pillarbox-event-dispatcher:${local.ecr_image_tag}"
      readonlyRootFilesystem = true

      portMappings = [
        {
          hostPort      = 8080
          containerPort = 8080
          protocol      = "tcp"
        }
      ]

      environment = [
        {
          name  = "PORT"
          value = "8080"
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.dispatch_log_group.name
          awslogs-region        = data.aws_region.current.name
          awslogs-stream-prefix = "ecs"
        }
      }
    }
  ])

  tags = {
    Name = "dispatch-task"
  }
}

# -----------------------------------
# ECS Service for Dispatch
# -----------------------------------

## ECS Service for dispatch tasks, integrated with ALB and service discovery

resource "aws_ecs_service" "dispatch_service" {
  name            = "dispatch-service"
  cluster         = aws_ecs_cluster.ecs_cluster.id
  task_definition = aws_ecs_task_definition.dispatch_task.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  # Public subnet with a public IP to reach ECR, CloudWatch Logs and SSM without VPC endpoints;
  # the security group only accepts traffic from inside the VPC
  network_configuration {
    subnets          = [data.aws_subnet.public_subnet.id]
    security_groups  = [aws_security_group.dispatch_task_sg.id]
    assign_public_ip = true
  }

  # Load balancer integration with the ALB target group
  load_balancer {
    target_group_arn = aws_alb_target_group.dispatch_alb_tg.arn
    container_name   = "pillarbox-event-dispatcher"
    container_port   = 8080
  }

  # Service registry for DNS-based service discovery
  service_registries {
    registry_arn = aws_service_discovery_service.dispatch_service_discovery.arn
  }

  depends_on = [aws_alb_listener_rule.allow_api_rule]
}

# -----------------------------------
# Service Discovery for Dispatch
# -----------------------------------

## Service Discovery for ECS tasks using private DNS

resource "aws_service_discovery_service" "dispatch_service_discovery" {
  name = "dispatch-service-discovery"

  # DNS configuration for service discovery
  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.service_discovery_namespace.id

    dns_records {
      type = "A"
      ttl  = 60
    }
  }

  # Custom health check configuration
  health_check_custom_config {
    failure_threshold = 1
  }

  tags = {
    Name = "dispatch-service"
  }
}
