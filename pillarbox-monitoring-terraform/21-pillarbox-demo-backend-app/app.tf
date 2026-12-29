# -----------------------------------
# Shared Application Load Balancer (20-pillarbox-monitoring-app)
# -----------------------------------
#
# The demo backend is served by the load balancer of the monitoring stack, which
# must be applied first. Its AWS names are those of the former dispatch one.

data "aws_lb" "shared_alb" {
  name = "dispatch-alb"
}

data "aws_lb_listener" "shared_https_listener" {
  load_balancer_arn = data.aws_lb.shared_alb.arn
  port              = 443
}

data "aws_security_group" "shared_alb_sg" {
  name   = "dispatch-alb-sg"
  vpc_id = data.aws_vpc.main_vpc.id
}

# -----------------------------------
# Target Group for Demo Backend
# -----------------------------------

## Target Group for demo backend service to route traffic to ECS tasks
resource "aws_alb_target_group" "demo_backend_alb_tg" {
  name        = "demo-backend-alb-tg"
  port        = 8080
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = data.aws_vpc.main_vpc.id

  health_check {
    healthy_threshold   = 3
    unhealthy_threshold = 3
    timeout             = 10
    interval            = 30
    protocol            = "HTTP"
    matcher             = "200"
    path                = "/v1/player/media"
  }

  tags = {
    Name = "demo-backend-alb-tg"
  }
}

# -----------------------------------
# ACM Certificate for Demo Backend
# -----------------------------------

# ACM Certificate for the backend service, validated via DNS
resource "aws_acm_certificate" "demo_backend_certificate" {
  domain_name       = local.demo-backend.domain_name
  validation_method = "DNS"

  tags = {
    Name = "demo-backend-acm-cert"
  }
}

# -----------------------------------
# Route 53 DNS Records for Demo Backend ALB
# -----------------------------------

# DNS record for the demo backend ALB
resource "aws_route53_record" "demo_backend_alb_dns" {
  provider = aws.prod
  zone_id  = data.aws_route53_zone.main_zone.zone_id
  name     = local.demo-backend.domain_name
  type     = "A"

  alias {
    name                   = data.aws_lb.shared_alb.dns_name
    zone_id                = data.aws_lb.shared_alb.zone_id
    evaluate_target_health = true
    # TODO Revert to evaluate_target_health = true
  }
}

# DNS record for ACM certificate validation
resource "aws_route53_record" "demo_backend_cert_validation" {
  provider = aws.prod
  for_each = {
    for dvo in aws_acm_certificate.demo_backend_certificate.domain_validation_options : dvo.domain_name => {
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

# Wait for the certificate to be issued before it is attached to the HTTPS listener
resource "aws_acm_certificate_validation" "demo_backend_certificate" {
  certificate_arn         = aws_acm_certificate.demo_backend_certificate.arn
  validation_record_fqdns = [for record in aws_route53_record.demo_backend_cert_validation : record.fqdn]
}

# -----------------------------------
# Shared ALB Rule for Demo Backend
# -----------------------------------

# Serve the demo backend certificate on the shared HTTPS listener (SNI)
resource "aws_lb_listener_certificate" "demo_backend_certificate" {
  listener_arn    = data.aws_lb_listener.shared_https_listener.arn
  certificate_arn = aws_acm_certificate_validation.demo_backend_certificate.certificate_arn
}

# Forward the demo backend domain to its target group
resource "aws_alb_listener_rule" "demo_backend_rule" {
  listener_arn = data.aws_lb_listener.shared_https_listener.arn
  priority     = 400

  action {
    type             = "forward"
    target_group_arn = aws_alb_target_group.demo_backend_alb_tg.arn
  }

  condition {
    host_header {
      values = [local.demo-backend.domain_name]
    }
  }

  tags = {
    Name = "demo-backend-https-rule"
  }
}

# -----------------------------------
# Security Group for Demo Backend ECS Tasks
# -----------------------------------

## Security Group for the demo backend ECS tasks to allow access from ALB

resource "aws_security_group" "demo_backend_task_sg" {
  name   = "demo-backend-sg"
  vpc_id = data.aws_vpc.main_vpc.id

  # Allow HTTP access from the ALB
  ingress {
    description     = "Allow HTTP access from the ALB"
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [data.aws_security_group.shared_alb_sg.id]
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
    Name = "demo-backend-sg"
  }
}

# -----------------------------------
# CloudWatch Log Group for Demo Backend
# -----------------------------------

resource "aws_cloudwatch_log_group" "demo_backend_log_group" {
  name              = "/ecs/pillarbox-demo-backend"
  retention_in_days = 7

  tags = {
    Name = "demo-backend-log-group"
  }
}

# -----------------------------------
# ECS Task Definition for Demo Backend
# -----------------------------------

resource "aws_ecs_task_definition" "demo_backend_task" {
  family                   = "pillarbox-demo-backend"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = local.demo-backend.task.cpu
  memory                   = local.demo-backend.task.memory
  execution_role_arn       = aws_iam_role.demo_backend_ecs_task_execution_role.arn
  task_role_arn            = aws_iam_role.demo_backend_ecs_task_role.arn

  # Graviton is about 20% cheaper than x86 on Fargate: the image must be published for linux/arm64
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  # Container definition for the demo backend service
  container_definitions = jsonencode([
    {
      name                   = "pillarbox-demo-backend"
      image                  = "${local.ecr_repository}/pillarbox-demo-backend:${local.ecr_image_tag}"
      readonlyRootFilesystem = true

      portMappings = [
        {
          hostPort      = 8080
          containerPort = 8080
          protocol      = "tcp"
        }
      ]

      environment = [
        { name = "ENABLE_FORWARDED_HEADERS", value = "true" },
        { name = "DATABASE_URL", value = "jdbc:postgresql://${aws_db_instance.demo_backend_postgresql.address}:${aws_db_instance.demo_backend_postgresql.port}/${aws_db_instance.demo_backend_postgresql.db_name}" },
        { name = "DATABASE_USER", value = local.postgresql.username },
        { name = "AUTH_ISSUER", value = local.auth_issuer },
        { name = "AUTH_CLIENT_ID", value = local.auth_client_id },
        { name = "AUTH_SCOPES", value = local.auth_scopes },
      ]

      # Sensitive Variables (Secrets)
      secrets = [
        {
          name      = "DATABASE_PASSWORD"
          valueFrom = aws_ssm_parameter.postgresql_admin_password.arn
        },
        {
          name      = "SESSION_COOKIE_SECRET"
          valueFrom = aws_ssm_parameter.session_cookie_secret.arn
        },
        {
          name      = "AUTH_CLIENT_SECRET"
          valueFrom = aws_ssm_parameter.auth_client_secret.arn
        },
        {
          name      = "DATABASE_ENCRYPTION_KEY"
          valueFrom = aws_ssm_parameter.database_encryption_key.arn
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.demo_backend_log_group.name
          awslogs-region        = data.aws_region.current.name
          awslogs-stream-prefix = "ecs"
        }
      }
    }
  ])

  tags = {
    Name = "demo-backend-task"
  }
}

# -----------------------------------
# ECS Service for Demo Backend
# -----------------------------------

## ECS Service for the demo backend tasks, integrated with ALB and service discovery

resource "aws_ecs_service" "demo_backend_service" {
  name            = "demo-backend-service"
  cluster         = aws_ecs_cluster.demo_backend_ecs_cluster.id
  task_definition = aws_ecs_task_definition.demo_backend_task.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  # Network configuration for Fargate tasks
  network_configuration {
    subnets          = [data.aws_subnet.public_subnet.id]
    security_groups  = [aws_security_group.demo_backend_task_sg.id]
    assign_public_ip = true
  }

  # Load balancer integration with the ALB target group
  load_balancer {
    target_group_arn = aws_alb_target_group.demo_backend_alb_tg.arn
    container_name   = "pillarbox-demo-backend"
    container_port   = 8080
  }

  depends_on = [aws_alb_listener_rule.demo_backend_rule]
}


resource "aws_ssm_parameter" "session_cookie_secret" {
  name        = "/demo-backend/session_cookie_secret"
  description = "Session Cookie Secret"
  type        = "SecureString"
  value       = local.session_cookie_secret

  tags = {
    Name = "demo-backend-session-cookie-secret"
  }
}


resource "aws_ssm_parameter" "auth_client_secret" {
  name        = "/demo-backend/auth_client_secret"
  description = "Auth Client Secret"
  type        = "SecureString"
  value       = local.auth_client_secret

  tags = {
    Name = "demo-backend-auth-client-secret"
  }
}


resource "aws_ssm_parameter" "database_encryption_key" {
  name        = "/demo-backend/database_encryption_key"
  description = "Database Encryption Key"
  type        = "SecureString"
  value       = local.database_encryption_key

  tags = {
    Name = "demo-backend-database-encryption-key"
  }
}


