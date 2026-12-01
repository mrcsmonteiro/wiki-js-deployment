# Public side of n8n: only the production webhook paths in var.n8n_public_webhooks
# reach the host, through CloudFront (VPC origin, no public IP) and the shared WAF.
# The allowlist is enforced three times:
#   1. AWS WAF (shared web ACL, host-scoped rule in the Wiki.js stack) using the
#      regex pattern set below
#   2. this CloudFront Function, which answers 404 for everything else, so
#      nothing about n8n is visible from outside
#   3. nginx on the host (exact locations rendered from the SSM parameter below)
# Each webhook also needs header auth or a signature check in n8n itself.

locals {
  webhook_methods = { for w in var.n8n_public_webhooks : w.path => w.methods }
}

# --- 1. WAF regex pattern set (read by name by the Wiki.js stack) ------------------------

resource "aws_wafv2_regex_pattern_set" "hooks_paths" {
  provider = aws.us_east_1

  name        = "${local.n8n_name}-hooks-paths"
  description = "n8n public webhook paths, exact match"
  scope       = "CLOUDFRONT"

  # An empty list is not allowed: "^$" never matches a path (paths start with /).
  dynamic "regular_expression" {
    for_each = length(var.n8n_public_webhooks) > 0 ? [for w in var.n8n_public_webhooks : "^/webhook/${w.path}$"] : ["^$"]
    content {
      regex_string = regular_expression.value
    }
  }

  tags = { Name = "${local.n8n_name}-hooks-paths" }
}

# --- 2. CloudFront Function ---------------------------------------------------------------

resource "aws_cloudfront_function" "hooks_allowlist" {
  name    = "${local.n8n_name}-hooks-allowlist"
  runtime = "cloudfront-js-2.0"
  comment = "n8n: allow only listed webhook paths and methods; 404 for everything else"
  publish = true

  code = <<-EOT
    var allowed = ${jsonencode(local.webhook_methods)};

    function handler(event) {
      var request = event.request;
      var prefix = '/webhook/';
      if (request.uri.indexOf(prefix) === 0) {
        var key = request.uri.substring(prefix.length);
        if (Object.prototype.hasOwnProperty.call(allowed, key) && allowed[key].indexOf(request.method) !== -1) {
          return request;
        }
      }
      return {
        statusCode: 404,
        statusDescription: 'Not Found',
        headers: { 'cache-control': { value: 'no-store' } }
      };
    }
  EOT
}

# --- 3. nginx allowlist on the host --------------------------------------------------------

# Read by n8n-render-config at boot (and when run by hand after a change):
# one "<path> <METHODS>" per line. SSM cannot store an empty String.
resource "aws_ssm_parameter" "public_webhook_paths" {
  name        = "${var.n8n_ssm_prefix}/public-webhook-paths"
  description = "n8n public webhook allowlist for nginx (path after /webhook/ and methods)"
  type        = "String"
  value = length(var.n8n_public_webhooks) > 0 ? join("\n", [
    for w in var.n8n_public_webhooks : "${w.path} ${join(",", w.methods)}"
  ]) : "# no public webhooks"
}

# --- CloudFront ------------------------------------------------------------------------------

# CloudFront reaches the host privately through a service-managed ENI. A new
# instance needs a new VPC origin (CloudFront refuses to update one in use), so
# the name carries the instance ID, like the Wiki.js host's.
resource "aws_cloudfront_vpc_origin" "n8n" {
  vpc_origin_endpoint_config {
    name                   = "${local.n8n_name}-${aws_instance.n8n.id}"
    arn                    = aws_instance.n8n.arn
    http_port              = 80
    https_port             = 443
    origin_protocol_policy = "http-only" # Private path inside AWS; nginx listens on 80.

    origin_ssl_protocols {
      items    = ["TLSv1.2"]
      quantity = 1
    }
  }

  tags = { Name = local.n8n_name }

  lifecycle {
    create_before_destroy = true
    replace_triggered_by  = [aws_instance.n8n.id]
  }
}

resource "aws_cloudfront_distribution" "hooks" {
  origin {
    domain_name = aws_instance.n8n.private_dns
    origin_id   = "N8nOrigin"

    vpc_origin_config {
      vpc_origin_id            = aws_cloudfront_vpc_origin.n8n.id
      origin_read_timeout      = 60
      origin_keepalive_timeout = 5
    }
  }

  enabled         = true
  is_ipv6_enabled = true
  comment         = "n8n public webhooks"
  aliases         = [var.n8n_webhook_host]
  web_acl_id      = data.aws_wafv2_web_acl.shared.arn

  default_cache_behavior {
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    target_origin_id         = "N8nOrigin"
    viewer_protocol_policy   = "https-only"
    compress                 = true
    cache_policy_id          = data.aws_cloudfront_cache_policy.caching_disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.hooks_allowlist.arn
    }
  }

  viewer_certificate {
    acm_certificate_arn      = data.aws_acm_certificate.wildcard.arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  tags = { Name = "${local.n8n_name}-hooks-cdn" }
}

resource "aws_route53_record" "hooks" {
  for_each = toset(["A", "AAAA"])

  zone_id = data.aws_route53_zone.public.zone_id
  name    = var.n8n_webhook_host
  type    = each.key

  alias {
    name                   = aws_cloudfront_distribution.hooks.domain_name
    zone_id                = aws_cloudfront_distribution.hooks.hosted_zone_id
    evaluate_target_health = false
  }
}
