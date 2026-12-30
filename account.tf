# Resources there is one of per AWS account, shared by every cog.
#
# These lived in evaluator-cog's state, behind create_* flags every other
# cog set to false. The budget's name still says "evaluator" because
# renaming a budget replaces it.

data "aws_caller_identity" "current" {}

# Where the budget and every cog's dead-letter alarm go: the ecosystem's
# contact address, CONTACT_TO_EMAIL in Doppler (this root's own project,
# synced to /mini-app-polis/infra/prd/; README.md, "Doppler layout"), read
# via Parameter Store rather than committed — this repository is public,
# and a tfvars file on a workstation is exactly what this repository exists
# to not need. Changing that secret moves these alerts too, and each SNS
# subscription then needs confirming again from the new inbox.
data "aws_ssm_parameter" "alert_email" {
  name = "/mini-app-polis/infra/prd/CONTACT_TO_EMAIL"
}

locals {
  alert_email = data.aws_ssm_parameter.alert_email.value
}

# ── Outbound identity federation ─────────────────────────────────────────

# Lets a role this account grants sts:GetWebIdentityToken ask STS for a
# signed token that names it, for a service outside AWS to trust in place of
# a stored credential. The account's issuer, issuer_identifier, serves the
# discovery document and keys those services verify the token with. Only
# the rotator's role is granted the call (cogs.tf); its Doppler identity
# trusts this issuer (doppler/oidc.tf). Destroying this disables the
# feature for the whole account.
resource "aws_iam_outbound_web_identity_federation" "this" {}

# ── Budget ───────────────────────────────────────────────────────────────

resource "aws_budgets_budget" "monthly" {
  name         = "evaluator-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.budget_limit_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # Actual spend, not forecast: a forecast on a near-zero baseline cries
  # wolf on the first of every month.
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 50
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [local.alert_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [local.alert_email]
  }
}

# ── GitHub OIDC ──────────────────────────────────────────────────────────

# How every cog's CI deploys without a long-lived key. One per account.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]

  # AWS no longer validates these for this issuer but the argument is
  # required. Both of GitHub's published values.
  thumbprint_list = [
    "6938fd4d98bab03faadb97b34396831e3780aea1",
    "1c58a3a8518e8759bf075b76b750d4f2df264fcd",
  ]
}

# ── The APIs' sending identities ─────────────────────────────────────────

# One user per API per environment, each allowed to send only to the queues
# that API uses there: a key that leaks from one API or from development
# starts none of the other's work. There is no OIDC path from Railway, so
# each has a long-lived access key, minted straight into Doppler and rotated
# by rotator-cog (cogs.tf, local.rotator_iam_users), never by Terraform.
#
# A queue is named here before its API can send to it: when an API starts
# using a new cog's queue, add it to that API's production and development
# lists. The queues each uses are api-kaianolevine-com's job_queue callers
# and api-deejaytools' worker_queue.
#
# Production's keys also publish their API's request metrics
# (common-python-utils request_metrics), and api-kaianolevine-com's the
# pipeline metrics it derives from GitHub's workflow runs
# (pipeline_metrics.tf). Neither API publishes metrics in development.
locals {
  api_producers = {
    "api-kaianolevine-com-producer-prd" = {
      queue_arns = [
        module.deejay.queue_arn,
        module.deejay_intake.queue_arn,
        module.deejay_library.queue_arn,
        module.evaluator.queue_arn,
        module.rotator.queue_arn,
        module.task_manager.queue_arn,
        module.task_refiner.queue_arn,
        module.transcription.queue_arn,
        module.wiki_curator.queue_arn,
      ]
      metrics_namespaces = ["MiniAppPolis/Api", "MiniAppPolis/Pipeline"]
    }
    "api-kaianolevine-com-producer-dev" = {
      queue_arns = [
        module.deejay_dev.queue_arn,
        module.deejay_intake_dev.queue_arn,
        module.deejay_library_dev.queue_arn,
        module.evaluator_dev.queue_arn,
        module.rotator_dev.queue_arn,
        module.task_manager_dev.queue_arn,
        module.task_refiner_dev.queue_arn,
        module.transcription_dev.queue_arn,
        module.wiki_curator_dev.queue_arn,
      ]
      metrics_namespaces = []
    }
    "api-deejaytools-producer-prd" = {
      queue_arns         = [module.deejaytools_worker.queue_arn]
      metrics_namespaces = ["MiniAppPolis/Api"]
    }
    "api-deejaytools-producer-dev" = {
      queue_arns         = [module.deejaytools_worker_dev.queue_arn]
      metrics_namespaces = []
    }
  }
}

resource "aws_iam_user" "api_producer" {
  for_each = local.api_producers

  name = each.key

  lifecycle {
    prevent_destroy = true
  }
}

data "aws_iam_policy_document" "api_producer" {
  for_each = local.api_producers

  # Send, and nothing else: the key can cause work to happen; it cannot
  # read, drain or dead-letter anything.
  statement {
    actions   = ["sqs:SendMessage"]
    resources = each.value.queue_arns
  }

  # PutMetricData has no resource-level permissions, so the namespace
  # condition is the whole boundary: it cannot forge a cog's metrics, but
  # each API could write the other's, as both publish under MiniAppPolis/Api.
  dynamic "statement" {
    for_each = length(each.value.metrics_namespaces) > 0 ? [each.value.metrics_namespaces] : []

    content {
      actions   = ["cloudwatch:PutMetricData"]
      resources = ["*"]

      condition {
        test     = "StringEquals"
        variable = "cloudwatch:namespace"
        values   = statement.value
      }
    }
  }
}

resource "aws_iam_user_policy" "api_producer" {
  for_each = local.api_producers

  # Renaming replaces it, and Terraform replaces an inline policy by delete
  # then create — a window where the API cannot enqueue.
  name   = "send"
  user   = aws_iam_user.api_producer[each.key].name
  policy = data.aws_iam_policy_document.api_producer[each.key].json
}

# The one user both APIs shared, in both environments, before each had its
# own. Its key keeps working until every API sends with its own key; then
# the key is deleted and this user and its policy are removed.
resource "aws_iam_user" "producer" {
  name = "evaluator-producer"

  lifecycle {
    prevent_destroy = true
  }
}

data "aws_iam_policy_document" "producer" {
  # Send, and nothing else, to any `*-jobs` queue in this account, standard
  # or FIFO. A new cog's queue is covered the moment it exists. The key can
  # cause work to happen; it cannot read, drain or dead-letter anything.
  statement {
    actions = ["sqs:SendMessage"]
    resources = [
      "arn:aws:sqs:${var.region}:${data.aws_caller_identity.current.account_id}:*-jobs",
      "arn:aws:sqs:${var.region}:${data.aws_caller_identity.current.account_id}:*-jobs.fifo",
    ]
  }

  # The same key publishes the API's request metrics (common-python-utils
  # request_metrics) and the pipeline metrics the API derives from GitHub's
  # workflow runs (pipeline_metrics.tf), rather than minting a second
  # long-lived credential for Railway. PutMetricData has no resource-level
  # permissions, so the namespace condition is the whole boundary: it can
  # write API and pipeline metrics and cannot forge a cog's.
  statement {
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["MiniAppPolis/Api", "MiniAppPolis/Pipeline"]
    }
  }
}

resource "aws_iam_user_policy" "producer" {
  # Renaming replaces it, and Terraform replaces an inline policy by delete
  # then create — a window where the API cannot enqueue.
  name   = "evaluator-producer-send"
  user   = aws_iam_user.producer.name
  policy = data.aws_iam_policy_document.producer.json
}
