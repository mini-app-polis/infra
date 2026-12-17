# Plaud transcripts by email. A Plaud Routine emails each finished
# recording's transcript to plaud@transcripts.kaianolevine.com; SES stores
# the email and invokes transcription-cog's function, which writes the
# transcript into the WCS input folder (transcription-cog,
# docs/PIPELINE.md, "Emailed Plaud transcripts"). Which senders are
# accepted is the function's check, from its PLAUD_INTAKE_SENDERS setting.
#
# The subdomain has its own MX record; kaianolevine.com's own mail is
# untouched.

locals {
  plaud_intake_bucket = "mini-app-polis-plaud-intake-${data.aws_caller_identity.current.account_id}"
}

module "plaud_intake" {
  source = "./modules/email-intake"

  name               = "plaud-intake"
  domain             = "transcripts.kaianolevine.com"
  recipients         = ["plaud@transcripts.kaianolevine.com"]
  cloudflare_zone_id = cloudflare_zone.this["kaianolevine.com"].id
  bucket             = local.plaud_intake_bucket

  function_name    = module.transcription.function_name
  worker_role_name = module.transcription.worker_role_name
}

# ── Development: the intake bucket the release check uses ───────────────
#
# No SES and no address: real mail stays production's. transcription-cog's
# release check puts a stand-in email here under a fresh id and invokes the
# development function with an SES-shaped event naming it, which is all the
# function reads from SES (README, "Development environment for a cog").
# Objects expire after a day.

locals {
  plaud_intake_dev_bucket = "mini-app-polis-plaud-intake-dev-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket" "plaud_intake_dev" {
  bucket = local.plaud_intake_dev_bucket
}

resource "aws_s3_bucket_server_side_encryption_configuration" "plaud_intake_dev" {
  bucket = aws_s3_bucket.plaud_intake_dev.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "plaud_intake_dev" {
  bucket = aws_s3_bucket.plaud_intake_dev.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "plaud_intake_dev" {
  bucket = aws_s3_bucket.plaud_intake_dev.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "plaud_intake_dev" {
  bucket = aws_s3_bucket.plaud_intake_dev.id

  rule {
    id     = "expire-release-check-mail"
    status = "Enabled"

    filter {}

    expiration {
      days = 1
    }
  }
}

resource "aws_s3_bucket_policy" "plaud_intake_dev" {
  bucket = aws_s3_bucket.plaud_intake_dev.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.plaud_intake_dev.arn, "${aws_s3_bucket.plaud_intake_dev.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.plaud_intake_dev]
}

# The development function reads the email it is told about.
resource "aws_iam_role_policy" "plaud_intake_dev_read" {
  name = "plaud-intake-dev-read-mail"
  role = module.transcription_dev.worker_role_name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = "${aws_s3_bucket.plaud_intake_dev.arn}/*"
    }]
  })
}

# The release check, which runs as the development deploy role, puts the
# stand-in email there.
resource "aws_iam_role_policy" "plaud_intake_dev_release_check" {
  name = "plaud-intake-dev-release-check"
  role = module.transcription_dev.deploy_role_name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:PutObject"]
      Resource = "${aws_s3_bucket.plaud_intake_dev.arn}/*"
    }]
  })
}
