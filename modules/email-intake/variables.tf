variable "name" {
  description = "Names the receipt rule set, its rule and the Lambda permission, e.g. \"plaud-intake\"."
  type        = string
}

variable "domain" {
  description = <<-EOT
    The domain mail is received on, a subdomain of a Cloudflare zone this
    configuration holds, e.g. "transcripts.kaianolevine.com". It gets its own
    MX record, so the zone's own mail is untouched.
  EOT
  type        = string
}

variable "recipients" {
  description = "The addresses on var.domain the rule accepts. Mail to any other address is not received."
  type        = list(string)

  validation {
    condition     = length(var.recipients) > 0
    error_message = "At least one recipient: a rule with none would receive every address on the domain."
  }
}

variable "cloudflare_zone_id" {
  description = "The Cloudflare zone var.domain is in, for its MX and SES verification records."
  type        = string
}

variable "bucket" {
  description = "The S3 bucket each email is stored in, keyed by its SES message id. Created here."
  type        = string
}

variable "object_expiration_days" {
  description = "Days a stored email is kept. The function reads it once, within minutes; this only bounds what is left behind."
  type        = number
  default     = 7
}

variable "function_name" {
  description = "The Lambda function SES invokes after storing an email."
  type        = string
}

variable "worker_role_name" {
  description = "That function's execution role, granted s3:GetObject on the bucket."
  type        = string
}
