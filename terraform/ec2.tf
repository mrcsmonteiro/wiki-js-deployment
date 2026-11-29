# Elastic IP of the 2.x host (origin.marcosms.com.au). Since the Wiki.js 3
# cutover and the PCA move (09.015) no public site uses it; it goes with the
# 2.x host (tracker 09.018).
resource "aws_eip" "wikijs_eip" {
  instance = aws_instance.wikijs_prod.id
  domain   = "vpc"
  tags     = merge(var.tags, { Name = "${local.name_prefix}-eip" })

  # Kept until the 2.x host is removed (rollback path for PCA and Wiki.js 2.x).
  lifecycle {
    prevent_destroy = true
  }
}