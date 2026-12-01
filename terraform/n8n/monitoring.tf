# Alarms for the n8n host, to the alert topic the Wiki.js stack owns. Same
# pattern as ../monitoring.tf. Actions stay off (var.n8n_alarm_actions_enabled)
# until the first boot is done, so the expected "down" state sends no email.

locals {
  n8n_alarm_prefix = local.n8n_name
  metric_namespace = "WikiJsProd"

  n8n_log_groups = {
    hooks_access = "/n8n-prod/nginx/hooks-access"
    hooks_error  = "/n8n-prod/nginx/hooks-error"
    backup       = "/n8n-prod/backup"
  }

  # One alarm per entry. dimensions go through tomap() so every entry has the
  # same type (map(string)) and the whole thing is a valid for_each map.
  n8n_alarms = {
    "system-status-check" = {
      namespace   = "AWS/EC2"
      metric      = "StatusCheckFailed_System"
      statistic   = "Maximum"
      period      = 60
      periods     = 2
      comparison  = "GreaterThanOrEqualToThreshold"
      threshold   = 1
      missing     = "missing"
      dimensions  = tomap({ InstanceId = aws_instance.n8n.id })
      description = "System status check failed; EC2 auto-recovery triggered."
    }
    "instance-status-check" = {
      namespace   = "AWS/EC2"
      metric      = "StatusCheckFailed_Instance"
      statistic   = "Maximum"
      period      = 60
      periods     = 3
      comparison  = "GreaterThanOrEqualToThreshold"
      threshold   = 1
      missing     = "missing"
      dimensions  = tomap({ InstanceId = aws_instance.n8n.id })
      description = "Instance status check failed (OS unreachable)."
    }
    "cpu-credits-low" = {
      namespace   = "AWS/EC2"
      metric      = "CPUCreditBalance"
      statistic   = "Average"
      period      = 300
      periods     = 3
      comparison  = "LessThanThreshold"
      threshold   = 30
      missing     = "missing"
      dimensions  = tomap({ InstanceId = aws_instance.n8n.id })
      description = "CPU credit balance low; the instance will be throttled to its baseline."
    }
    "memory-high" = {
      namespace   = "CWAgent"
      metric      = "mem_used_percent"
      statistic   = "Average"
      period      = 300
      periods     = 3
      comparison  = "GreaterThanThreshold"
      threshold   = 90
      missing     = "breaching"
      dimensions  = tomap({ InstanceId = aws_instance.n8n.id })
      description = "Memory used above 90% for 15 minutes, or the CloudWatch agent stopped reporting."
    }
    "disk-root-high" = {
      namespace   = "CWAgent"
      metric      = "disk_used_percent"
      statistic   = "Maximum"
      period      = 300
      periods     = 2
      comparison  = "GreaterThanThreshold"
      threshold   = 85
      missing     = "missing"
      dimensions  = tomap({ InstanceId = aws_instance.n8n.id, path = "/", fstype = "ext4" })
      description = "Root disk above 85% used."
    }
    "disk-data-high" = {
      namespace   = "CWAgent"
      metric      = "disk_used_percent"
      statistic   = "Maximum"
      period      = 300
      periods     = 2
      comparison  = "GreaterThanThreshold"
      threshold   = 80
      missing     = "missing"
      dimensions  = tomap({ InstanceId = aws_instance.n8n.id, path = "/data", fstype = "ext4" })
      description = "Data volume above 80% used."
    }
    "down" = {
      namespace   = local.metric_namespace
      metric      = "AppUp"
      statistic   = "Minimum"
      period      = 300
      periods     = 2
      comparison  = "LessThanThreshold"
      threshold   = 1
      missing     = "breaching"
      dimensions  = tomap({ App = "n8n" })
      description = "n8n failed its local health probe for 10 minutes (or the probe stopped)."
    }
  }
}

resource "aws_cloudwatch_log_group" "n8n" {
  for_each = local.n8n_log_groups

  name              = each.value
  retention_in_days = var.n8n_log_retention_days

  tags = { Name = each.value }
}

resource "aws_cloudwatch_metric_alarm" "n8n" {
  for_each = local.n8n_alarms

  alarm_name          = "${local.n8n_alarm_prefix}-${each.key}"
  alarm_description   = each.value.description
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  dimensions          = each.value.dimensions
  statistic           = each.value.statistic
  period              = each.value.period
  evaluation_periods  = each.value.periods
  comparison_operator = each.value.comparison
  threshold           = each.value.threshold
  treat_missing_data  = each.value.missing
  actions_enabled     = var.n8n_alarm_actions_enabled

  alarm_actions = concat(
    [data.aws_sns_topic.alerts.arn],
    each.key == "system-status-check" ? ["arn:aws:automate:${var.aws_region}:ec2:recover"] : [],
  )
  ok_actions = [data.aws_sns_topic.alerts.arn]
}

# No successful nightly backup in 26 hours.
resource "aws_cloudwatch_metric_alarm" "n8n_backup" {
  alarm_name          = "${local.n8n_alarm_prefix}-backup-missing"
  alarm_description   = "No successful nightly n8n backup to S3 in 26 hours."
  namespace           = local.metric_namespace
  metric_name         = "BackupSucceeded"
  dimensions          = { App = "n8n" }
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 26
  datapoints_to_alarm = 26
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  actions_enabled     = var.n8n_alarm_actions_enabled
  alarm_actions       = [data.aws_sns_topic.alerts.arn]
  ok_actions          = [data.aws_sns_topic.alerts.arn]
}
