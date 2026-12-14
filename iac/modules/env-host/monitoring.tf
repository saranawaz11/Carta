resource "aws_cloudwatch_log_group" "app" {
  for_each          = var.log_group_names
  name              = "/${var.project}/${var.environment}/${each.key}"
  retention_in_days = var.log_retention_days
}

resource "aws_sns_topic" "alerts" {
  name = "${local.name}-host-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

data "aws_region" "current" {}

locals {
  # Route 53 health-check metrics and their alarms are only in us-east-1.
  # If the host runs in another region, a second SNS topic in us-east-1 is needed.
  create_route53_alerts = data.aws_region.current.region != "us-east-1"
}

resource "aws_sns_topic" "route53_alerts" {
  count  = local.create_route53_alerts ? 1 : 0
  region = "us-east-1"
  name   = "${local.name}-route53-alerts"
}

resource "aws_sns_topic_subscription" "route53_email" {
  count     = local.create_route53_alerts ? 1 : 0
  region    = "us-east-1"
  topic_arn = aws_sns_topic.route53_alerts[0].arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_route53_health_check" "public" {
  fqdn              = var.hostname
  port              = 443
  type              = "HTTPS_STR_MATCH"
  resource_path     = "/api/ready"
  search_string     = "\"status\":\"ready\""
  request_interval  = 30
  failure_threshold = 3
  enable_sni        = true

  tags = { Name = "${local.name}-public-ready" }
}

resource "aws_cloudwatch_metric_alarm" "public_health" {
  region              = "us-east-1"
  alarm_name          = "${local.name}-public-health"
  alarm_description   = "Public HTTPS readiness check is unhealthy"
  namespace           = "AWS/Route53"
  metric_name         = "HealthCheckStatus"
  dimensions          = { HealthCheckId = aws_route53_health_check.public.id }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [local.create_route53_alerts ? aws_sns_topic.route53_alerts[0].arn : aws_sns_topic.alerts.arn]
  ok_actions          = [local.create_route53_alerts ? aws_sns_topic.route53_alerts[0].arn : aws_sns_topic.alerts.arn]
}

# Host or hypervisor problem. Missing data (stopped instance) also counts as bad.
resource "aws_cloudwatch_metric_alarm" "status_check" {
  alarm_name          = "${local.name}-host-status-check-failed"
  alarm_description   = "EC2 system or instance status check is failing"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed"
  dimensions          = { InstanceId = aws_instance.host.id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "${local.name}-host-cpu-high"
  alarm_description   = "CPU above 80% for 15 minutes"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = aws_instance.host.id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "memory_high" {
  alarm_name          = "${local.name}-memory-high"
  alarm_description   = "Memory above 85% for 5 minutes or agent metrics missing"
  namespace           = "CWAgent"
  metric_name         = "mem_used_percent"
  dimensions          = { InstanceId = aws_instance.host.id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 1
  threshold           = 85
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "disk_high" {
  for_each = {
    root  = "/"
    redis = "/var/lib/${local.app_name}/redis"
  }

  alarm_name          = "${local.name}-${each.key}-disk-high"
  alarm_description   = "${each.value} disk above 80% for 5 minutes or agent metrics missing"
  namespace           = "CWAgent"
  metric_name         = "disk_used_percent"
  dimensions          = { InstanceId = aws_instance.host.id, path = each.value }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 1
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "container_health" {
  alarm_name          = "${local.name}-container-health"
  alarm_description   = "A required container is stopped or unhealthy, the Redis volume is unmounted, or the monitor stopped"
  namespace           = "${local.metrics_prefix}/Host"
  metric_name         = "HostChecksFailed"
  dimensions          = { Environment = var.environment }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "snapshot_failed" {
  alarm_name          = "${local.name}-redis-snapshot-failed"
  alarm_description   = "Redis DLM snapshot creation failed"
  namespace           = "AWS/EBS"
  metric_name         = "SnapshotsCreateFailed"
  dimensions          = { DLMPolicyId = aws_dlm_lifecycle_policy.redis.id }
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "snapshot_missing" {
  alarm_name          = "${local.name}-redis-snapshot-missing"
  alarm_description   = "No successful Redis DLM snapshot reported for two daily periods"
  namespace           = "AWS/EBS"
  metric_name         = "SnapshotsCreateCompleted"
  dimensions          = { DLMPolicyId = aws_dlm_lifecycle_policy.redis.id }
  statistic           = "Sum"
  period              = 86400
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

locals {
  log_signals = {
    proxy_5xx = {
      group = "proxy", metric = "Proxy5xx", pattern = "{ $.status >= 500 && $.status < 600 }", threshold = 5
    }
    auth_401 = {
      group = "proxy", metric = "Auth401", pattern = "{ $.status = 401 }", threshold = 10
    }
    backend_errors = {
      group = "backend", metric = "BackendErrors", pattern = "?ERROR ?Traceback", threshold = 1
    }
    deploy_failed = {
      group = "deploy", metric = "DeployFailed", pattern = "?ERROR ?FAIL ?FAILED ?CARTA_DEPLOY_FAILED", threshold = 1
    }
    openai_errors = {
      group = "backend", metric = "OpenAIErrors", pattern = "?CARTA_OPENAI_ERROR ?\"Could not open OpenAI transcription session\" ?\"openai.RateLimitError\" ?\"openai.APITimeoutError\" ?\"openai.APIConnectionError\"", threshold = 1
    }
    transcription_errors = {
      group = "backend", metric = "TranscriptionErrors", pattern = "?CARTA_TRANSCRIPTION_ERROR ?\"Transcription relay failed\"", threshold = 1
    }
    redis_errors = {
      group = "backend", metric = "RedisErrors", pattern = "?CARTA_REDIS_ERROR ?\"Scoped chat storage failed\" ?\"redis.exceptions.ConnectionError\"", threshold = 1
    }
    database_errors = {
      group = "backend", metric = "DatabaseErrors", pattern = "CARTA_DATABASE_ERROR", threshold = 1
    }
  }
}

resource "aws_cloudwatch_log_metric_filter" "signal" {
  for_each       = local.log_signals
  name           = "${local.name}-${each.key}"
  log_group_name = aws_cloudwatch_log_group.app[each.value.group].name
  pattern        = each.value.pattern

  metric_transformation {
    name          = each.value.metric
    namespace     = "${local.metrics_prefix}/${var.environment}"
    value         = "1"
    default_value = 0
    unit          = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "log_signal" {
  for_each = local.log_signals

  alarm_name          = "${local.name}-${each.key}"
  alarm_description   = "${each.value.metric} reached ${each.value.threshold} in 5 minutes"
  namespace           = "${local.metrics_prefix}/${var.environment}"
  metric_name         = each.value.metric
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
  depends_on          = [aws_cloudwatch_log_metric_filter.signal]
}

resource "aws_cloudwatch_metric_alarm" "cert_expiry" {
  count = var.enable_cert_alarm ? 1 : 0

  alarm_name          = "${local.name}-host-cert-expiry"
  alarm_description   = "TLS certificate under 14 days, renewal failing, or metric stopped"
  namespace           = "${local.metrics_prefix}/Host"
  metric_name         = "CertDaysToExpiry"
  dimensions          = { Environment = var.environment }
  statistic           = "Minimum"
  period              = 3600
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  threshold           = 14
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}