# Resources there is one of per AWS account, shared by every cog.
#
# These lived in evaluator-cog's state, behind create_* flags every other
# cog set to false. Their names still say "evaluator" because renaming a
# budget or an IAM user replaces it — and replacing the producer user
# invalidates the access key the API enqueues with.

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

# ── The API's sending identity ───────────────────────────────────────────

# The APIs' one producer identity: api-kaianolevine-com enqueues with it,
# and api-deejaytools with the same key (doppler/railway.tf) for
# deejaytools-worker-cog's queue. Its access key is minted by hand straight
# into Doppler (`aws iam create-access-key --user-name evaluator-producer`), never by
# Terraform. There is no OIDC path from Railway, so this is the account's
# one long-lived credential — the thing most worth a rotation reminder.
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
