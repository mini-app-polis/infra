# The canonical pipeline's metrics: each stage's duration and outcome, and
# the alarm on a failing streak on main.
#
# api-kaianolevine-com publishes them under MiniAppPolis/Pipeline, with the
# producer key (account.tf), as it records each pipeline run from the org
# webhook (its services/pipeline_metrics.py). The stage metrics carry only
# a Stage dimension, so their count follows the pipeline's stages and not
# the fleet's size. Per-repository figures (deployment frequency, lead
# time, change failure rate, time to restore) are on Pipeline Health, from
# the API's GET /v1/pipeline/delivery, not here.

locals {
  # Failing runs on main in a row, in any one repository, at which the alarm
  # fires. A first failure is re-run by the API's CI signals; a second is a
  # streak, the same point at which those signals open an Issue.
  pipeline_main_streak_alarm = 2
}

# Its own topic, so the email says which system it is about — the same
# reasoning as api_alerts and data_alerts. Stays PendingConfirmation,
# delivering nothing, until the emailed link is clicked.
resource "aws_sns_topic" "pipeline_alerts" {
  name = "mini-app-polis-pipeline-alerts"
}

resource "aws_sns_topic_subscription" "pipeline_alerts_email" {
  topic_arn = aws_sns_topic.pipeline_alerts.arn
  protocol  = "email"
  endpoint  = local.alert_email
}

# MainFailingStreak is published only when a run on main finishes, as the
# longest current failing streak on main across the fleet. Between runs
# there is nothing to read, and nothing has changed: missing data is
# ignored, so the alarm holds its state until the next run on main says
# otherwise. Runs on dev publish no streak.
resource "aws_cloudwatch_metric_alarm" "pipeline_main_failing" {
  alarm_name          = "pipeline-main-failing-streak"
  alarm_description   = "A repository's pipeline has failed on main ${local.pipeline_main_streak_alarm} or more runs in a row. Pipeline Health (software.kaianolevine.com/pipeline) names the repository and when it started failing; its CI signal Issue has the runs."
  namespace           = "MiniAppPolis/Pipeline"
  metric_name         = "MainFailingStreak"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = local.pipeline_main_streak_alarm
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "ignore"

  alarm_actions = [aws_sns_topic.pipeline_alerts.arn]
  ok_actions    = [aws_sns_topic.pipeline_alerts.arn]
}

# Its own dashboard, so the services one stays under the free 50 metrics:
# the stage searches below return one series per stage.
resource "aws_cloudwatch_dashboard" "pipeline" {
  dashboard_name = "mini-app-polis-pipeline"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "text"
        x      = 0
        y      = 0
        width  = 24
        height = 2
        properties = {
          markdown = "## mini-app-polis pipeline\nEvery stage of every canonical pipeline run, on any branch, as api-kaianolevine-com records it from GitHub's workflow runs; the streak is main only. Per-repository delivery figures are on [Pipeline Health](https://software.kaianolevine.com/pipeline). Defined in mini-app-polis/infra `pipeline_metrics.tf`."
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 2
        width  = 8
        height = 6
        properties = {
          title  = "Failing streak on main (longest in the fleet)"
          region = var.region
          view   = "timeSeries"
          stat   = "Maximum"
          period = 300
          metrics = [
            ["MiniAppPolis/Pipeline", "MainFailingStreak", { label = "runs", color = "#d62728" }],
          ]
          annotations = {
            horizontal = [{ label = "alarm", value = local.pipeline_main_streak_alarm }]
          }
        }
      },
      {
        type   = "metric"
        x      = 8
        y      = 2
        width  = 8
        height = 6
        properties = {
          title  = "Stage duration (s), hourly average"
          region = var.region
          view   = "timeSeries"
          period = 3600
          metrics = [
            [{ expression = "SEARCH('{MiniAppPolis/Pipeline,Stage} MetricName=\"StageDuration\"', 'Average', 3600)", id = "duration", label = "" }],
          ]
        }
      },
      {
        type   = "metric"
        x      = 16
        y      = 2
        width  = 8
        height = 6
        properties = {
          title  = "Stage failure rate (0 to 1), daily"
          region = var.region
          view   = "timeSeries"
          period = 86400
          metrics = [
            [{ expression = "SEARCH('{MiniAppPolis/Pipeline,Stage} MetricName=\"StageFailed\"', 'Average', 86400)", id = "failed", label = "" }],
          ]
        }
      },
    ]
  })
}

output "pipeline_dashboard_url" {
  description = "The pipeline dashboard in the CloudWatch console."
  value       = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${aws_cloudwatch_dashboard.pipeline.dashboard_name}"
}
