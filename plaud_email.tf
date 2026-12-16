# Plaud transcripts by email. Plaud's AutoFlow emails each finished
# recording's transcript to plaud@transcripts.kaianolevine.com; SES stores
# the email and invokes transcription-cog's function, which writes the
# transcript into the WCS input folder (transcription-cog,
# docs/PIPELINE.md, "Emailed Plaud transcripts"). Only Plaud's sender is
# accepted, and that check is the function's.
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
