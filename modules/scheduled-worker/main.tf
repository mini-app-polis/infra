# A function on a schedule: no queue, no event source mapping. For a cog
# whose work is to look at something every so often — watcher-cog, which
# lists its Drive folders once a minute and asks the API for what it finds.
#
# The sibling of modules/cog-worker, not a mode of it: giving that module's
# queue a count would move the address of every live cog's queue. The
# function, its role, its log group and the deploy role are the same shape
# there and here, and should stay so.
#
# The cog's repository owns the function's code and deploys it with
# UpdateFunctionCode, nothing more. Everything else is here.

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  tags = { Component = "${var.name}-worker" }

  # The worker's own Doppler project is named for its repository. Its prd
  # config holds each parameter under the name the code reads, as a
  # reference to the vault value the module block names, and syncs to a
  # prefix of its own (README.md, "Doppler layout").
  doppler_project = element(split("/", var.github_repo), 1)

  ssm_prefix = "/mini-app-polis/${local.doppler_project}/prd/"

  ssm_parameters          = { for name in keys(var.ssm_parameters) : name => name }
  ssm_optional_parameters = { for name in keys(var.ssm_optional_parameters) : name => name }

  ssm_parameter_arns = [
    for p in distinct(values(merge(local.ssm_parameters, local.ssm_optional_parameters))) :
    "arn:aws:ssm:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:parameter${local.ssm_prefix}${p}"
  ]

  # The names whose vault value is in mini-app-polis-settings, sorted and
  # comma-separated: every name loaded at cold start whose vault name is not
  # in non_settings_names. Names only, never a value, and never a name that
  # references mini-app-polis-secrets. The worker logs a setting's value
  # only when its name is here.
  settings_allowlist = join(",", sort([
    for name, source in merge(var.ssm_parameters, var.ssm_optional_parameters) : name
    if !contains(var.non_settings_names, source)
  ]))
}

# ── Worker ───────────────────────────────────────────────────────────────

data "aws_iam_policy_document" "worker_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "worker" {
  name               = "${var.name}-worker"
  assume_role_policy = data.aws_iam_policy_document.worker_assume.json
  tags               = local.tags
}

data "aws_iam_policy_document" "worker" {
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.worker.arn}:*"]
  }

  # Its own secrets, by name. GetParameters and nothing wider; see
  # modules/cog-worker for why.
  dynamic "statement" {
    for_each = length(local.ssm_parameter_arns) > 0 ? [1] : []
    content {
      actions   = ["ssm:GetParameters"]
      resources = local.ssm_parameter_arns
    }
  }
}

resource "aws_iam_role_policy" "worker" {
  name   = "${var.name}-worker"
  role   = aws_iam_role.worker.id
  policy = data.aws_iam_policy_document.worker.json
}

# Declared rather than left to Lambda, which creates one that retains
# forever. A once-a-minute function writes a lot of nothing; keep its
# empty ticks to a line and its retention short.
resource "aws_cloudwatch_log_group" "worker" {
  name              = "/aws/lambda/${var.name}-worker"
  retention_in_days = var.log_retention_days
  tags              = local.tags
}

# Bootstrap payload; see modules/cog-worker. Not runnable, so a tick that
# fires before the first deploy fails loudly instead of doing nothing.
data "archive_file" "bootstrap" {
  type        = "zip"
  output_path = "${path.root}/.terraform/bootstrap-${var.name}.zip"

  source {
    filename = "PLACEHOLDER"
    content  = "Replaced by the first CI deploy. See modules/scheduled-worker/main.tf.\n"
  }
}

resource "aws_lambda_function" "worker" {
  function_name = "${var.name}-worker"
  role          = aws_iam_role.worker.arn
  runtime       = var.runtime
  handler       = var.handler
  architectures = [var.architecture]

  filename         = data.archive_file.bootstrap.output_path
  source_code_hash = data.archive_file.bootstrap.output_base64sha256

  timeout     = var.timeout_seconds
  memory_size = var.memory_mb

  # One slot per schedule target. Every target fires on the same tick, so a
  # smaller reservation throttles the rest, serialises them behind the
  # first, and drops any still waiting when maximum_event_age runs out —
  # undoing the fan-out. Overlap with a slow previous tick is harmless: the
  # API's claims make the second ask a no-op.
  # Each cron job has a slot of its own too, so a job that lands on a tick
  # neither throttles a folder nor waits behind one.
  reserved_concurrent_executions = length(var.schedule_targets) + length(var.cron_jobs)

  environment {
    variables = merge(
      {
        ENVIRONMENT         = "production"
        KAIANO_API_BASE_URL = var.api_base_url
      },
      var.environment,
      {
        SSM_PREFIX              = local.ssm_prefix
        SSM_PARAMETERS          = jsonencode(local.ssm_parameters)
        SSM_OPTIONAL_PARAMETERS = jsonencode(local.ssm_optional_parameters)
        SETTINGS_ALLOWLIST      = local.settings_allowlist
      },
    )
  }

  depends_on = [aws_cloudwatch_log_group.worker]

  lifecycle {
    # Terraform owns the configuration; CI owns the code.
    ignore_changes = [filename, source_code_hash]

    precondition {
      condition     = var.timeout_seconds < var.schedule_interval_seconds
      error_message = "timeout_seconds must be shorter than the schedule interval, or a slow tick runs into the next one."
    }
  }

  tags = local.tags
}

# A scheduled invocation is asynchronous, and Lambda retries a failed or
# throttled async event for up to six hours by default. Here the next tick
# is the retry: a stale tick replayed later only duplicates it, and a
# backlog of them would crowd out the current one. So: no retries, and an
# event older than one interval is dropped. maximum_retry_attempts covers
# function errors only; a throttled event is retried until its age runs
# out, which is why the reservation above matches the target count. A
# drop shows as AsyncEventsDropped on the services dashboard.
resource "aws_lambda_function_event_invoke_config" "worker" {
  function_name                = aws_lambda_function.worker.function_name
  maximum_retry_attempts       = 0
  maximum_event_age_in_seconds = max(60, var.schedule_interval_seconds)
}

# ── Schedule ─────────────────────────────────────────────────────────────

resource "aws_cloudwatch_event_rule" "schedule" {
  name                = "${var.name}-schedule"
  description         = "Invokes ${var.name}-worker every ${var.schedule_interval_seconds}s."
  schedule_expression = var.schedule_interval_seconds == 60 ? "rate(1 minute)" : "rate(${var.schedule_interval_seconds / 60} minutes)"

  # The cutover switch. Off, the function exists and can be deployed and
  # invoked by hand while whatever it replaces is still running.
  state = var.enabled ? "ENABLED" : "DISABLED"

  tags = local.tags
}

# One target per entry in schedule_targets, all on the one rule, so every
# entry is invoked on every tick in its own invocation. The default entry
# keeps the original single target, with no event, and its generated id.
resource "aws_cloudwatch_event_target" "schedule" {
  for_each = var.schedule_targets

  rule      = aws_cloudwatch_event_rule.schedule.name
  arn       = aws_lambda_function.worker.arn
  target_id = each.key == "default" ? null : "${var.name}-${each.key}"
  input     = length(each.value) == 0 ? null : jsonencode(each.value)
}

moved {
  from = aws_cloudwatch_event_target.schedule
  to   = aws_cloudwatch_event_target.schedule["default"]
}

resource "aws_lambda_permission" "schedule" {
  statement_id  = "AllowEventBridgeSchedule"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.worker.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.schedule.arn
}

# One rule per cron job: a job runs on its own clock, not the tick's, and
# EventBridge's five targets per rule are the tick's to spend. A failed job
# is an error invocation, counted by the error alarm like a failed tick;
# with no retries, the next scheduled run is the retry.
resource "aws_cloudwatch_event_rule" "cron_job" {
  for_each = var.cron_jobs

  name                = "${var.name}-${each.key}"
  description         = "Invokes ${var.name}-worker for ${each.key} at ${each.value.schedule_expression}."
  schedule_expression = each.value.schedule_expression
  state               = var.enabled ? "ENABLED" : "DISABLED"

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "cron_job" {
  for_each = var.cron_jobs

  rule      = aws_cloudwatch_event_rule.cron_job[each.key].name
  arn       = aws_lambda_function.worker.arn
  target_id = "${var.name}-${each.key}"
  input     = jsonencode(each.value.event)
}

resource "aws_lambda_permission" "cron_job" {
  for_each = var.cron_jobs

  statement_id  = "AllowEventBridge-${each.key}"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.worker.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.cron_job[each.key].arn
}

# ── Deploy ───────────────────────────────────────────────────────────────

data "aws_iam_policy_document" "deploy_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [var.github_oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Without this, any repository on GitHub could assume the role. Two
    # subjects, both of main: the canonical pipeline's deploy stage runs in
    # the repository's `production` environment, whose only deployment
    # branch is main, and its verify stage, which reads the function, runs
    # on main outside any environment. A pull request or another branch in
    # the cog's repository cannot push code to the production function.
    #
    # Only the immutable subject is trusted:
    # repo:<owner>@<owner id>/<repo>@<repo id>, which a rename or a
    # re-registered name cannot take over. Every cog repository issues it
    # (created after GitHub made it the default, or opted in).
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        "${local.github_subject}:environment:production",
        "${local.github_subject}:ref:refs/heads/main",
      ]
    }
  }
}

resource "aws_iam_role" "deploy" {
  name               = "${var.name}-ci-deploy"
  assume_role_policy = data.aws_iam_policy_document.deploy_assume.json
  tags               = local.tags
}

data "aws_iam_policy_document" "deploy" {
  statement {
    actions = [
      "lambda:UpdateFunctionCode",
      "lambda:GetFunction",
      "lambda:GetFunctionConfiguration",
    ]
    resources = [aws_lambda_function.worker.arn]
  }
}

resource "aws_iam_role_policy" "deploy" {
  name   = "${var.name}-ci-deploy"
  role   = aws_iam_role.deploy.id
  policy = data.aws_iam_policy_document.deploy.json
}

# ── Alerting ─────────────────────────────────────────────────────────────

resource "aws_sns_topic" "alerts" {
  name = "${var.name}-alerts"
  tags = local.tags
}

# Stays PendingConfirmation — delivering nothing — until the emailed link is
# clicked. Applying cleanly is not the same as being wired up.
resource "aws_sns_topic_subscription" "alerts_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# The once-per-outage signal. A failed tick is an error invocation; the
# function has no memory to report the first one and stay quiet after, so
# the alarm does it: it notifies on the change into ALARM and back to OK,
# not on every failed tick. Several failing ticks in a window, so one
# transient Drive or API error does not page. A schedule that stops firing
# produces no data here at all — Healthchecks, which fires on absence, is
# what catches that.
resource "aws_cloudwatch_metric_alarm" "errors" {
  alarm_name          = "${var.name}-failing"
  alarm_description   = "${var.name}-worker ticks are failing. Its log group and Sentry say which folder and why."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  statistic           = "Sum"
  period              = var.schedule_interval_seconds
  evaluation_periods  = var.error_alarm_window
  datapoints_to_alarm = var.error_alarm_threshold
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    FunctionName = aws_lambda_function.worker.function_name
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  tags = local.tags
}

locals {
  github_owner      = element(split("/", var.github_repo), 0)
  github_repository = element(split("/", var.github_repo), 1)
  # The repository's numeric id: from the repository this block holds, or
  # given by the block that holds it.
  github_repository_id = var.create_repository ? module.repository[0].repo_id : var.github_repository_id
  # The repository's immutable OIDC subject prefix, which the deploy role
  # trusts.
  github_subject = "repo:${local.github_owner}@${var.github_owner_id}/${local.github_repository}@${local.github_repository_id}"
}

# The cog's GitHub repository, in the fleet's shape: adding the module
# block is all it takes to create it. Actions variables reach it through
# doppler/github.tf.
module "repository" {
  source = "../github-repo"
  count  = var.create_repository ? 1 : 0

  name                         = element(split("/", var.github_repo), 1)
  has_wiki                     = var.repository_settings.has_wiki
  default_workflow_permissions = var.repository_settings.default_workflow_permissions
}
