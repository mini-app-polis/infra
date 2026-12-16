# Receiving email into a Lambda function through SES.
#
# Mail to var.recipients on var.domain reaches SES (the domain's MX record),
# which stores the whole message in a bucket under its SES message id and
# then invokes var.function_name asynchronously with the message's metadata.
# The function reads the stored message itself. Both actions are one rule,
# in order, so the object exists before the function is called.
#
# SES receiving keeps one active receipt rule set per account and region,
# and this module declares it. A second use of SES receiving in this account
# is another rule in that set, not another instance of this module.

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  tags = { Component = var.name }

  rule_set_name = "${var.name}-rules"
  rule_name     = var.name

  # SES checks its permission to invoke the function and to write the bucket
  # when the rule is created, so both name the rule by ARN before it exists.
  rule_arn = "arn:aws:ses:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:receipt-rule-set/${local.rule_set_name}:receipt-rule/${local.rule_name}"
}

# ── Domain ───────────────────────────────────────────────────────────────

resource "aws_ses_domain_identity" "this" {
  domain = var.domain
}

resource "cloudflare_dns_record" "verification" {
  zone_id = var.cloudflare_zone_id
  name    = "_amazonses.${var.domain}"
  type    = "TXT"
  content = "\"${aws_ses_domain_identity.this.verification_token}\""
  proxied = false
  ttl     = 1
}

resource "cloudflare_dns_record" "mx" {
  zone_id  = var.cloudflare_zone_id
  name     = var.domain
  type     = "MX"
  content  = "inbound-smtp.${data.aws_region.current.region}.amazonaws.com"
  priority = 10
  proxied  = false
  ttl      = 1
}

# Waits for SES to see the TXT record, so an apply ends with the domain
# verified rather than pending.
resource "aws_ses_domain_identity_verification" "this" {
  domain     = aws_ses_domain_identity.this.domain
  depends_on = [cloudflare_dns_record.verification]
}

# ── Bucket ───────────────────────────────────────────────────────────────

resource "aws_s3_bucket" "mail" {
  bucket = var.bucket
  tags   = local.tags
}

resource "aws_s3_bucket_server_side_encryption_configuration" "mail" {
  bucket = aws_s3_bucket.mail.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "mail" {
  bucket = aws_s3_bucket.mail.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ACLs off; access is IAM and the bucket policy only.
resource "aws_s3_bucket_ownership_controls" "mail" {
  bucket = aws_s3_bucket.mail.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# A stored email has been read by the time anyone would look; nothing here
# is the record of it.
resource "aws_s3_bucket_lifecycle_configuration" "mail" {
  bucket = aws_s3_bucket.mail.id

  rule {
    id     = "expire-received-mail"
    status = "Enabled"

    filter {}

    expiration {
      days = var.object_expiration_days
    }
  }
}

data "aws_iam_policy_document" "mail_bucket" {
  # SES writes each message, for this account's rule only.
  statement {
    sid       = "AllowSESPut"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.mail.arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["ses.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [local.rule_arn]
    }
  }

  # Refuse anything not over TLS.
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.mail.arn,
      "${aws_s3_bucket.mail.arn}/*",
    ]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "mail" {
  bucket = aws_s3_bucket.mail.id
  policy = data.aws_iam_policy_document.mail_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.mail]
}

# ── The function ─────────────────────────────────────────────────────────

# It reads the message it is invoked for, and nothing else in the account.
data "aws_iam_policy_document" "read_mail" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.mail.arn}/*"]
  }
}

resource "aws_iam_role_policy" "read_mail" {
  name   = "${var.name}-read-mail"
  role   = var.worker_role_name
  policy = data.aws_iam_policy_document.read_mail.json
}

resource "aws_lambda_permission" "ses" {
  statement_id   = "AllowSESInvoke-${var.name}"
  action         = "lambda:InvokeFunction"
  function_name  = var.function_name
  principal      = "ses.amazonaws.com"
  source_account = data.aws_caller_identity.current.account_id
  source_arn     = local.rule_arn
}

# ── Rules ────────────────────────────────────────────────────────────────

resource "aws_ses_receipt_rule_set" "this" {
  rule_set_name = local.rule_set_name
}

resource "aws_ses_active_receipt_rule_set" "this" {
  rule_set_name = aws_ses_receipt_rule_set.this.rule_set_name
}

resource "aws_ses_receipt_rule" "this" {
  name          = local.rule_name
  rule_set_name = aws_ses_receipt_rule_set.this.rule_set_name
  recipients    = var.recipients
  enabled       = true

  # The verdicts the function checks (SPF, DKIM) come with scanning on.
  scan_enabled = true
  tls_policy   = "Require"

  s3_action {
    position    = 1
    bucket_name = aws_s3_bucket.mail.bucket
  }

  lambda_action {
    position        = 2
    function_arn    = "arn:aws:lambda:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:function:${var.function_name}"
    invocation_type = "Event"
  }

  depends_on = [
    aws_s3_bucket_policy.mail,
    aws_lambda_permission.ses,
    aws_ses_domain_identity_verification.this,
  ]
}
