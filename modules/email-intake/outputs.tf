output "bucket" {
  description = "The bucket each received email is stored in."
  value       = aws_s3_bucket.mail.bucket
}

output "recipients" {
  description = "The addresses mail is received on."
  value       = var.recipients
}

output "rule_set_name" {
  description = "The active receipt rule set. One per account and region."
  value       = aws_ses_receipt_rule_set.this.rule_set_name
}
