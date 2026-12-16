variable "name" {
  description = "The cog's short name: \"watcher\", not \"watcher-cog\". Every resource is named from it."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*[a-z0-9]$", var.name)) && !endswith(var.name, "-cog")
    error_message = "name is the cog's short name in lowercase, without the -cog suffix."
  }
}

variable "github_repo" {
  description = "owner/repo whose workflows may assume the deploy role."
  type        = string
}

variable "github_repository_id" {
  description = "The numeric id of github_repo, for a block that does not hold the repository itself (create_repository = false). A block that holds it reads the id from it."
  type        = number
  default     = null
}

variable "github_owner_id" {
  description = "The numeric id of github_repo's owner, as the immutable OIDC subject names it."
  type        = string
  default     = "270520182"
}

variable "github_oidc_provider_arn" {
  description = "The account's GitHub OIDC provider, from the root's account.tf."
  type        = string
}

variable "alert_email" {
  description = "Where the failing-ticks alarm goes. The subscription must be confirmed by hand before it delivers anything."
  type        = string
}

variable "api_base_url" {
  description = "api-kaianolevine-com."
  type        = string
}

# ── The function ─────────────────────────────────────────────────────────

variable "handler" {
  description = "Must match the cog's deploy job (lambda-deploy.yml `handler`)."
  type        = string
}

variable "architecture" {
  description = "Must match the deploy job's `architecture`."
  type        = string

  validation {
    condition     = contains(["arm64", "x86_64"], var.architecture)
    error_message = "architecture is arm64 or x86_64."
  }
}

variable "runtime" {
  description = "Must match the deploy job's `python-version`."
  type        = string
  default     = "python3.14"
}

variable "timeout_seconds" {
  description = "Above the slowest tick, and below the schedule interval so a slow tick cannot run into the next."
  type        = number
}

variable "memory_mb" {
  description = "Lambda scales CPU with memory."
  type        = number
}

variable "environment" {
  description = "Non-secret configuration beyond ENVIRONMENT, KAIANO_API_BASE_URL, the SSM_* names and SETTINGS_ALLOWLIST. Lands in state and in every plan."
  type        = map(string)
  default     = {}
}

# ── Schedule ─────────────────────────────────────────────────────────────

variable "schedule_interval_seconds" {
  description = "How often the function is invoked. A whole number of minutes; EventBridge's floor is one."
  type        = number
  default     = 60

  validation {
    condition     = var.schedule_interval_seconds >= 60 && var.schedule_interval_seconds % 60 == 0
    error_message = "schedule_interval_seconds is a whole number of minutes, at least 60."
  }
}

variable "schedule_targets" {
  description = <<-EOT
    One invocation per entry on every schedule tick, each passed its map as
    the event. The default is a single target with an empty event. A worker
    that fans out — one invocation per folder, say — lists one entry per
    unit of work, so each fails, times out and alarms on its own.
  EOT
  type        = map(map(string))
  default     = { default = {} }

  validation {
    # EventBridge's limit on targets per rule.
    condition     = length(var.schedule_targets) >= 1 && length(var.schedule_targets) <= 5
    error_message = "schedule_targets has between 1 and 5 entries (EventBridge's per-rule limit)."
  }
}

variable "cron_jobs" {
  description = <<-EOT
    Invocations on their own schedule, beside the tick: a nightly job, say.
    Each entry gets its own rule, invoking the function with its event at
    its schedule_expression (an EventBridge cron() or rate(), in UTC). The
    enabled switch turns these off with the tick.
  EOT
  type = map(object({
    schedule_expression = string
    event               = map(string)
  }))
  default = {}

  validation {
    condition = alltrue([
      for job in values(var.cron_jobs) :
      can(regex("^(cron|rate)\\(.+\\)$", job.schedule_expression))
    ])
    error_message = "Each cron_jobs schedule_expression is cron(...) or rate(...)."
  }
}

variable "enabled" {
  description = "Whether the schedule fires. Off until cutover: the function can be deployed and invoked by hand while the service it replaces still runs."
  type        = bool
  default     = true
}

variable "error_alarm_window" {
  description = "Ticks the failing alarm looks back over."
  type        = number
  default     = 5
}

variable "error_alarm_threshold" {
  description = "Failed ticks within the window that put the alarm into ALARM. Above one, so a single transient error does not page."
  type        = number
  default     = 3

  validation {
    condition     = var.error_alarm_threshold >= 1 && var.error_alarm_threshold <= var.error_alarm_window
    error_message = "error_alarm_threshold is between 1 and error_alarm_window."
  }
}

# ── Secrets, by name ─────────────────────────────────────────────────────

variable "ssm_parameters" {
  description = "Environment variable name → the name of its value in the vault (mini-app-polis-secrets or mini-app-polis-settings, prd). The worker's own Doppler config references it under the variable's name, synced to /mini-app-polis/<repository>/prd/. Loaded at cold start; a missing one fails it."
  type        = map(string)
}

variable "ssm_optional_parameters" {
  description = "As ssm_parameters, for settings the code has its own default for."
  type        = map(string)
  default     = {}
}

variable "non_settings_names" {
  description = <<-DESC
    Vault names whose value is not in mini-app-polis-settings: the secrets,
    in mini-app-polis-secrets (doppler/vault_secret_names.tf.json), and
    Spotify's and TIDAL's (doppler/spotify_names.tf.json,
    doppler/tidal_names.tf.json). Every other vault name an
    ssm_parameters or ssm_optional_parameters entry names is a setting, and
    its environment variable name is in SETTINGS_ALLOWLIST. No default, so
    no worker can leave the secrets out and list them as settings.
  DESC
  type        = set(string)
}

variable "log_retention_days" {
  description = "CloudWatch Logs retains forever by default."
  type        = number
  default     = 14
}

variable "create_repository" {
  description = "Whether this block creates and holds the cog's GitHub repository (github_repo) in the fleet's shape. False for a second function of a cog whose repository another block already holds."
  type        = bool
  default     = true
}

variable "repository_settings" {
  description = "How the cog's repository differs from the fleet's shape (modules/github-repo), while it does."
  type = object({
    has_wiki                     = optional(bool, false)
    default_workflow_permissions = optional(string, "write")
  })
  default = {}
}
