# OS patching for the n8n host with Systems Manager Patch Manager and AWS's
# default Ubuntu patch baseline, the same pattern as the wiki host
# (../patching.tf) but with its own window, one hour later, so the two hosts
# never reboot together.
#
# Unattended upgrades install security updates daily but never reboot. This
# weekly window installs everything the baseline approves and reboots if
# needed. Every n8n unit is enabled at boot, so n8n comes back by itself
# (about 2 minutes). Webhook calls during that gap get an error from
# CloudFront. The "down" alarm needs 10 minutes of failed probes, so a normal
# reboot sends no email.

resource "aws_ssm_maintenance_window" "n8n_patching" {
  name              = "${local.n8n_name}-patching"
  description       = "Weekly OS patching and reboot for the n8n host"
  schedule          = var.n8n_patch_window_schedule
  schedule_timezone = "Australia/Melbourne"
  duration          = 2
  cutoff            = 1

  allow_unassociated_targets = false

  tags = { Name = "${local.n8n_name}-patching" }
}

resource "aws_ssm_maintenance_window_target" "n8n_patching" {
  window_id     = aws_ssm_maintenance_window.n8n_patching.id
  name          = local.n8n_name
  description   = "The n8n host, by instance ID"
  resource_type = "INSTANCE"

  targets {
    key    = "InstanceIds"
    values = [aws_instance.n8n.id]
  }
}

resource "aws_ssm_maintenance_window_task" "n8n_patch_install" {
  window_id       = aws_ssm_maintenance_window.n8n_patching.id
  name            = "install-patches"
  description     = "AWS-RunPatchBaseline Install, reboot if needed"
  task_type       = "RUN_COMMAND"
  task_arn        = "AWS-RunPatchBaseline"
  priority        = 1
  max_concurrency = "1"
  max_errors      = "1"

  targets {
    key    = "WindowTargetIds"
    values = [aws_ssm_maintenance_window_target.n8n_patching.id]
  }

  task_invocation_parameters {
    run_command_parameters {
      timeout_seconds = 3600

      parameter {
        name   = "Operation"
        values = ["Install"]
      }

      parameter {
        name   = "RebootOption"
        values = ["RebootIfNeeded"]
      }
    }
  }
}

# Daily scan (no install, no reboot) keeps patch compliance current between
# the weekly windows.
resource "aws_ssm_association" "n8n_patch_scan" {
  name                = "AWS-RunPatchBaseline"
  association_name    = "${local.n8n_name}-patch-scan"
  schedule_expression = "rate(1 day)"

  parameters = {
    Operation = "Scan"
  }

  targets {
    key    = "InstanceIds"
    values = [aws_instance.n8n.id]
  }
}

# Email when the window fails or times out. The shared alerts topic already
# lets EventBridge in this account publish to it.
resource "aws_cloudwatch_event_rule" "n8n_patch_failed" {
  name        = "${local.n8n_alarm_prefix}-patch-window-failed"
  description = "The weekly n8n patch maintenance window failed or timed out."

  event_pattern = jsonencode({
    source        = ["aws.ssm"]
    "detail-type" = ["Maintenance Window Execution State-change Notification"]
    detail = {
      "window-id" = [aws_ssm_maintenance_window.n8n_patching.id]
      status      = ["FAILED", "TIMED_OUT"]
    }
  })
}

resource "aws_cloudwatch_event_target" "n8n_patch_failed" {
  rule = aws_cloudwatch_event_rule.n8n_patch_failed.name
  arn  = data.aws_sns_topic.alerts.arn
}
