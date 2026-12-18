### API Gateway (HTTP API) ###

# Single public entry point of the environment (ADR-009). This stack owns the API itself (ADR-010); other stacks
# only attach routes to it: workshop-auth-lambda adds POST /auth/customer (customer-cpf-authentication, D1) and the
# phase 3 step 5 adds the VPC Link + internal NLB route to the application. Keeping the API here keeps the
# repository dependencies acyclic: infra-k8s <- auth-lambda.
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

  # Applies to every route and counts all callers together (no per-IP limit: HTTP APIs do not support WAF). It
  # slows down CPF brute force, but an abusive caller can also exhaust it for legitimate customers (429).
  default_route_settings {
    throttling_burst_limit = var.http_api_throttling_burst_limit
    throttling_rate_limit  = var.http_api_throttling_rate_limit
  }
}
