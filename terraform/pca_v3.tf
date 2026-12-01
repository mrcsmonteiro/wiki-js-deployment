# PCA Practice on the Wiki.js 3 host (tracker 09.015).
#
# PCA gets its own CloudFront distribution on the same VPC origin as the wiki:
# TLS ends at CloudFront with the existing *.marcosms.com.au certificate, and
# the host's nginx routes by Host header (ansible role pca). The distribution
# exists from the start; var.pca_origin decides where pca.marcosms.com.au
# points, so the move is: build and test, then flip DNS.

resource "aws_cloudfront_distribution" "pca" {
  origin {
    domain_name = aws_instance.wikijs_v3.private_dns
    origin_id   = "PcaV3Origin"

    vpc_origin_config {
      vpc_origin_id            = aws_cloudfront_vpc_origin.wikijs_v3.id
      origin_read_timeout      = 60
      origin_keepalive_timeout = 5
    }
  }

  enabled         = true
  is_ipv6_enabled = true
  comment         = "PCA Practice on the Wiki.js 3 host"
  aliases         = [var.pca_domain_name]
  web_acl_id      = var.enable_waf ? aws_wafv2_web_acl.wikijs[0].arn : null

  # AllViewer forwards Host (nginx routes on it) and Authorization (Basic Auth).
  default_cache_behavior {
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    target_origin_id         = "PcaV3Origin"
    viewer_protocol_policy   = "redirect-to-https"
    compress                 = true
    cache_policy_id          = data.aws_cloudfront_cache_policy.caching_disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer.id
  }

  viewer_certificate {
    acm_certificate_arn      = var.existing_acm_certificate_arn # *.marcosms.com.au
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  tags = { Name = "pca-v3-cdn" }
}

# Was a hand-made A record to the 2.x host's Elastic IP; allow_overwrite lets
# Terraform take it over without an import.
resource "aws_route53_record" "pca" {
  zone_id         = data.aws_route53_zone.public.zone_id
  name            = var.pca_domain_name
  type            = "A"
  allow_overwrite = true

  ttl     = var.pca_origin == "legacy" ? 300 : null
  records = var.pca_origin == "legacy" ? [aws_eip.wikijs_eip.public_ip] : null

  dynamic "alias" {
    for_each = var.pca_origin == "v3" ? [1] : []
    content {
      name                   = aws_cloudfront_distribution.pca.domain_name
      zone_id                = aws_cloudfront_distribution.pca.hosted_zone_id
      evaluate_target_health = false
    }
  }
}

resource "aws_route53_record" "pca_aaaa" {
  count = var.pca_origin == "v3" ? 1 : 0

  zone_id = data.aws_route53_zone.public.zone_id
  name    = var.pca_domain_name
  type    = "AAAA"

  alias {
    name                   = aws_cloudfront_distribution.pca.domain_name
    zone_id                = aws_cloudfront_distribution.pca.hosted_zone_id
    evaluate_target_health = false
  }
}

# Temporary: lets the hosts hand PCA's files to each other through the backup
# bucket (migration/ prefix) during the move. Set pca_migration = false and
# apply afterwards; delete the migration/ objects.
resource "aws_iam_role_policy" "pca_migration" {
  count = var.pca_migration ? 1 : 0

  name = "pca-migration"
  role = aws_iam_role.ssm_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "PcaMigrationHandOff"
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject"]
        Resource = "${aws_s3_bucket.backups.arn}/migration/*"
      },
    ]
  })
}

output "pca_cloudfront_domain_name" {
  description = "CloudFront name of the PCA distribution (test before flipping pca_origin)."
  value       = aws_cloudfront_distribution.pca.domain_name
}
