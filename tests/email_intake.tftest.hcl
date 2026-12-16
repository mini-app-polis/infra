# modules/email-intake: mail to the named addresses on a subdomain is
# stored and handed to one function, and nothing wider. Planned against
# mocked providers, so it reads nothing from AWS or Cloudflare:
#
#   terraform init && terraform test

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{}"
    }
  }
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
  mock_data "aws_region" {
    defaults = {
      region = "us-east-1"
    }
  }
}
mock_provider "cloudflare" {}

variables {
  name               = "example-intake"
  domain             = "mail.example.com"
  recipients         = ["inbox@mail.example.com"]
  cloudflare_zone_id = "zone-id"
  bucket             = "example-intake-bucket"
  function_name      = "example-worker"
  worker_role_name   = "example-worker"
}

run "receives_only_the_named_addresses_into_the_function" {
  command = plan

  module {
    source = "./modules/email-intake"
  }

  assert {
    condition     = aws_ses_receipt_rule.this.recipients == toset(["inbox@mail.example.com"])
    error_message = "The rule receives the named addresses, not the whole domain."
  }

  assert {
    condition     = one(aws_ses_receipt_rule.this.s3_action).position == 1 && one(aws_ses_receipt_rule.this.lambda_action).position == 2
    error_message = "The email is stored before the function is invoked to read it."
  }

  assert {
    condition     = one(aws_ses_receipt_rule.this.lambda_action).function_arn == "arn:aws:lambda:us-east-1:123456789012:function:example-worker"
    error_message = "The rule invokes the named function."
  }

  assert {
    condition     = one(aws_ses_receipt_rule.this.lambda_action).invocation_type == "Event"
    error_message = "SES invokes asynchronously, so Lambda retries a failed invocation."
  }

  assert {
    condition     = aws_ses_receipt_rule.this.scan_enabled == true
    error_message = "Scanning is on: the function checks the SPF and DKIM verdicts it produces."
  }

  assert {
    condition     = aws_lambda_permission.ses.principal == "ses.amazonaws.com" && aws_lambda_permission.ses.source_arn == "arn:aws:ses:us-east-1:123456789012:receipt-rule-set/example-intake-rules:receipt-rule/example-intake"
    error_message = "Only this account's rule may invoke the function."
  }

  assert {
    condition     = aws_ses_active_receipt_rule_set.this.rule_set_name == aws_ses_receipt_rule_set.this.rule_set_name
    error_message = "The module's rule set is the active one."
  }
}

run "the_subdomain_gets_its_own_mx_record" {
  command = plan

  module {
    source = "./modules/email-intake"
  }

  assert {
    condition     = cloudflare_dns_record.mx.name == "mail.example.com" && cloudflare_dns_record.mx.content == "inbound-smtp.us-east-1.amazonaws.com"
    error_message = "The subdomain's MX record points at SES inbound in the region."
  }

  assert {
    condition     = cloudflare_dns_record.verification.name == "_amazonses.mail.example.com"
    error_message = "The SES verification record is on the subdomain."
  }
}

run "stored_mail_is_private_and_expires" {
  command = plan

  module {
    source = "./modules/email-intake"
  }

  assert {
    condition     = aws_s3_bucket_public_access_block.mail.block_public_policy && aws_s3_bucket_public_access_block.mail.restrict_public_buckets
    error_message = "The bucket is never public."
  }

  assert {
    condition     = one(one(aws_s3_bucket_lifecycle_configuration.mail.rule).expiration).days == 7
    error_message = "Stored mail expires after the default week."
  }

  assert {
    condition     = aws_iam_role_policy.read_mail.role == "example-worker"
    error_message = "The function's own role is the one granted the read."
  }
}

run "a_rule_without_recipients_is_refused" {
  command = plan

  module {
    source = "./modules/email-intake"
  }

  variables {
    recipients = []
  }

  expect_failures = [var.recipients]
}
