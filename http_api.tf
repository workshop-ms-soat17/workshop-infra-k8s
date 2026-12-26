### API Gateway (HTTP API) ###

# Single public entry point of the environment (ADR-009). This stack owns the API itself (ADR-010); other stacks
# may attach routes to it: workshop-auth-lambda adds POST /auth/customer (customer-cpf-authentication, D1). The
# application routes live in app_routing.tf. Keeping the API here keeps the repository dependencies acyclic:
# infra-k8s <- auth-lambda.
resource "aws_apigatewayv2_api" "this" {
  name          = "workshop-hml"
  protocol_type = "HTTP"
  description   = "Workshop management system entry point (hml)."
}

# "$default" answers at the root of the URL (no /stage prefix). auto_deploy publishes every route another stack
# attaches; without it a new route would be stored but not served until a manual deployment.
resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.this.id
  name        = "$default"
  auto_deploy = true

  # Applies to every route without its own limit below, including the CPF login of workshop-auth-lambda: a new route
  # is born restricted. It counts all callers together (no per-IP limit: HTTP APIs do not support WAF), so it slows
  # down CPF brute force, but an abusive caller can also exhaust it for legitimate customers (429).
  default_route_settings {
    throttling_burst_limit = var.http_api_throttling_burst_limit
    throttling_rate_limit  = var.http_api_throttling_rate_limit
  }

  # The key comes from the route resource, not from the map: AWS rejects a limit for a route that does not exist yet,
  # and the reference makes Terraform create the route first. For the same reason the limit of the Lambda route cannot
  # be declared here.
  dynamic "route_settings" {
    for_each = { for key, route in local.app_routes : key => route.throttling if route.throttling != null }

    content {
      route_key              = aws_apigatewayv2_route.app[route_settings.key].route_key
      throttling_burst_limit = route_settings.value.burst_limit
      throttling_rate_limit  = route_settings.value.rate_limit
    }
  }

  # No caller IP, query string, headers or body: the customer search carries the CPF in "?document=". Requests to
  # unpublished paths (404) were not logged in the lab test of 2026-12-19.
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.http_api.arn
    format = jsonencode({
      requestId               = "$context.requestId"
      requestTime             = "$context.requestTime"
      httpMethod              = "$context.httpMethod"
      routeKey                = "$context.routeKey"
      path                    = "$context.path"
      status                  = "$context.status"
      responseLatency         = "$context.responseLatency"
      integrationLatency      = "$context.integrationLatency"
      integrationErrorMessage = "$context.integrationErrorMessage"
    })
  }
}

# Created here, not by AWS on the first request, so the retention is set and the destroy removes it.
resource "aws_cloudwatch_log_group" "http_api" {
  name              = "/aws/apigateway/${aws_apigatewayv2_api.this.name}"
  retention_in_days = 3
}
