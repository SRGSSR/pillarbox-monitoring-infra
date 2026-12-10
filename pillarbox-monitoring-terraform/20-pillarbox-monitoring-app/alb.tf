# -----------------------------------
# Shared Application Load Balancer
# -----------------------------------
#
# One load balancer serves every public service of the account: dispatch,
# Grafana, Quanthea (prod only) and the demo backend (21-pillarbox-demo-backend-app).
# Each service adds a host-based rule on the HTTPS listener and attaches its own
# certificate to it (SNI). An ALB is billed per hour plus one public IPv4 per AZ,
# whatever its traffic.
#
# It is the former dispatch load balancer: the AWS names keep their "dispatch"
# prefix because renaming them would replace the load balancer and its DNS name.
# 21-pillarbox-demo-backend-app looks them up by these names.

resource "aws_security_group" "shared_alb_sg" {
  name   = "dispatch-alb-sg"
  vpc_id = data.aws_vpc.main_vpc.id

  # Allow HTTP access from the internet
  ingress {
    description = "Allow HTTP access from the internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Allow HTTPS access from the internet
  ingress {
    description = "Allow HTTPS access from the internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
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
    Name = "dispatch-alb-sg"
  }
}

resource "aws_alb" "shared_alb" {
  name                             = "dispatch-alb"
  subnets                          = data.aws_subnets.public_subnets.ids
  security_groups                  = [aws_security_group.shared_alb_sg.id]
  enable_cross_zone_load_balancing = true
  idle_timeout                     = 300 # Quanthea streams its answers as server-sent events

  tags = {
    Name = "dispatch-alb"
  }
}

# HTTP Listener to redirect traffic to HTTPS
resource "aws_alb_listener" "shared_http_listener" {
  load_balancer_arn = aws_alb.shared_alb.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"
    redirect {
      protocol    = "HTTPS"
      port        = "443"
      status_code = "HTTP_301" # Permanent redirect
    }
  }

  tags = {
    Name = "dispatch-http-listener"
  }
}

# HTTPS Listener: the dispatch certificate is the default one, the other
# services attach theirs with aws_lb_listener_certificate
resource "aws_alb_listener" "shared_https_listener" {
  load_balancer_arn = aws_alb.shared_alb.arn
  port              = 443
  protocol          = "HTTPS"

  ssl_policy      = "ELBSecurityPolicy-2016-08"
  certificate_arn = aws_acm_certificate.dispatch_certificate.arn

  # Default action returns 403 Forbidden for requests no service rule matches
  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "403 Forbidden"
      status_code  = "403"
    }
  }

  tags = {
    Name = "dispatch-https-listener"
  }
}
