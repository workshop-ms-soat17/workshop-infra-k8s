### Path from the HTTP API to the application (api-gateway-application-routing, D1) ###
#
#   HTTP API -> VPC Link -> internal NLB:80 -> nodes:app_node_port -> any ready application pod
#
# Terraform owns the load balancer, instead of a Kubernetes Service of type LoadBalancer, so its listener ARN exists
# before the application is deployed and the application repository creates no infrastructure. Until that deploy the
# target group has no healthy node and the routes answer 5xx.

### Security groups: each hop accepts only the previous one ###

resource "aws_security_group" "vpc_link" {
  name        = "${var.cluster_name}-vpc-link"
  description = "HTTP API VPC Link: reaches only the internal load balancer"
  vpc_id      = aws_vpc.this.id
}

resource "aws_security_group" "app_lb" {
  name        = "${var.cluster_name}-app-lb"
  description = "Internal load balancer of the application: only the VPC Link gets in"
  vpc_id      = aws_vpc.this.id
}

resource "aws_vpc_security_group_egress_rule" "vpc_link_to_lb" {
  security_group_id            = aws_security_group.vpc_link.id
  referenced_security_group_id = aws_security_group.app_lb.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  description                  = "HTTP to the internal load balancer"
}

resource "aws_vpc_security_group_ingress_rule" "lb_from_vpc_link" {
  security_group_id            = aws_security_group.app_lb.id
  referenced_security_group_id = aws_security_group.vpc_link.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  description                  = "HTTP from the HTTP API VPC Link"
}

# Covers both the forwarded traffic and the health checks, which use the same port.
resource "aws_vpc_security_group_egress_rule" "lb_to_nodes" {
  security_group_id            = aws_security_group.app_lb.id
  referenced_security_group_id = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = var.app_node_port
  to_port                      = var.app_node_port
  description                  = "Application NodePort on the nodes"
}

# The group itself is created by EKS and attached to the managed nodes; this stack only adds one rule to it.
resource "aws_vpc_security_group_ingress_rule" "nodes_from_lb" {
  security_group_id            = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
  referenced_security_group_id = aws_security_group.app_lb.id
  ip_protocol                  = "tcp"
  from_port                    = var.app_node_port
  to_port                      = var.app_node_port
  description                  = "Application NodePort from the internal load balancer"
}

### Internal load balancer ###

# "internal": only private addresses, so nothing outside the VPC can call the application without the HTTP API.
# The security group must be set here: AWS does not accept adding the first one to an existing NLB.
resource "aws_lb" "app" {
  name               = "${var.cluster_name}-app"
  load_balancer_type = "network"
  internal           = true
  subnets            = aws_subnet.private[*].id
  security_groups    = [aws_security_group.app_lb.id]

  # With one node per zone, losing a node would otherwise leave the load balancer address of its zone without targets.
  enable_cross_zone_load_balancing = true
}

resource "aws_lb_target_group" "app" {
  name                 = "${var.cluster_name}-app"
  vpc_id               = aws_vpc.this.id
  target_type          = "instance"
  protocol             = "TCP"
  port                 = var.app_node_port
  deregistration_delay = 30

  # Readiness includes the database. The Service sends the check to any ready pod, so a node is healthy as long as
  # the application as a whole can answer.
  health_check {
    protocol            = "HTTP"
    path                = local.app_readiness_path
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_listener" "app" {
  load_balancer_arn = aws_lb.app.arn
  protocol          = "TCP"
  port              = 80

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# Attached to the Auto Scaling Group behind the managed node group, not to the instances: a replaced node registers
# itself.
resource "aws_autoscaling_attachment" "app" {
  autoscaling_group_name = aws_eks_node_group.this.resources[0].autoscaling_groups[0].name
  lb_target_group_arn    = aws_lb_target_group.app.arn
}

### HTTP API integrations and routes ###

resource "aws_apigatewayv2_vpc_link" "app" {
  name               = "${var.cluster_name}-app"
  subnet_ids         = aws_subnet.private[*].id
  security_group_ids = [aws_security_group.vpc_link.id]
}

locals {
  app_readiness_path = "/actuator/health/readiness"

  # Path each integration sends to the application. "$request.path" keeps the original one, which is part of the HMAC
  # signature of the external estimate gateway (ADR-007).
  app_integrations = {
    api    = "$request.path"
    health = local.app_readiness_path
  }

  # Everything else answers 404 at the HTTP API: Swagger UI, /v3/api-docs and the other /actuator paths are not
  # published. Routes without a limit here use the restrictive default of the stage.
  app_routes = {
    "POST /api/auth/login" = { integration = "api", throttling = var.staff_login_throttling }
    "ANY /api/{proxy+}"    = { integration = "api", throttling = var.app_throttling }
    "GET /health"          = { integration = "health", throttling = null }
  }
}

resource "aws_apigatewayv2_integration" "app" {
  for_each = local.app_integrations

  api_id             = aws_apigatewayv2_api.this.id
  description        = "Application (${each.key}) through the internal load balancer"
  integration_type   = "HTTP_PROXY"
  integration_method = "ANY"
  integration_uri    = aws_lb_listener.app.arn
  connection_type    = "VPC_LINK"
  connection_id      = aws_apigatewayv2_vpc_link.app.id

  # Below the 30 s the functional spec allows for an unavailable application.
  timeout_milliseconds = 29000

  # "overwrite", not "append": a request ID sent by the caller is discarded. The HTTP API returns the same ID to the
  # caller in the apigw-requestid header. The Authorization and HMAC headers pass through untouched.
  request_parameters = {
    "overwrite:path"                = each.value
    "overwrite:header.X-Request-Id" = "$context.requestId"
  }
}

resource "aws_apigatewayv2_route" "app" {
  for_each = local.app_routes

  api_id    = aws_apigatewayv2_api.this.id
  route_key = each.key
  target    = "integrations/${aws_apigatewayv2_integration.app[each.value.integration].id}"
}
