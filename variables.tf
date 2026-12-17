variable "region" {
  description = "Everything in this account lives in US East, next to the Railway fleet the workers call back to."
  type        = string
  default     = "us-east-1"
}

variable "doppler_workplace_id" {
  description = "Doppler workplace ID, the external ID on the sync role's trust policy. Not a secret: it only works together with Doppler's own credentials."
  type        = string
  default     = "20209dff73a41e59b6c6"
}

variable "kaiano_api_base_url" {
  description = "api-kaianolevine-com, which every worker calls back to."
  type        = string
  default     = "https://api.kaianolevine.com"
}

variable "kaiano_api_dev_base_url" {
  description = "api-kaianolevine-com in development, which the cogs' development functions call back to."
  type        = string
  default     = "https://dev-api.kaianolevine.com"
}

variable "deejaytools_api_base_url" {
  description = "api-deejaytools, which deejaytools-worker-cog calls back to."
  type        = string
  default     = "https://api.deejaytools.com"
}

variable "deejaytools_api_dev_base_url" {
  description = "api-deejaytools in development (api-dev), which deejaytools-worker-cog's development function calls back to."
  type        = string
  default     = "https://api-dev.deejaytools.com"
}

variable "budget_limit_usd" {
  description = "Monthly budget. Set low on purpose — this should never fire."
  type        = number
  default     = 10
}

variable "cloudflare_account_id" {
  description = "The Cloudflare account every zone, Pages project and Worker lives in. Not a secret: it appears in every dashboard URL and does nothing without a token."
  type        = string
  default     = "0314578fe75f14199c748d0065583f93"
}
