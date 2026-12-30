# Railway: each service reads its own Doppler config, synced to the service
# itself rather than to the environment's shared variables, so Railway holds
# only what each service reads.
#
# A service's config is in the project named for the repository that
# deploys it: api-kaianolevine-com and api-deejaytools each have prd and
# dev; db-ops has a root prd holding what all three of its crons read and a
# branch config per cron (prd_poller, prd_backup, prd_drill), which inherits
# the root's, and a dev root for local runs. The syncs themselves are made
# in the dashboard: the provider has no Railway sync resource.
#
# The names are copies of what each repository's .railway/railway.ts
# declares (its SHARED list, or db-ops' common and per-service lists),
# which owns them. A name added there is added here in the same change.
#
# Every NAME_PREVIOUS a service accepts is referenced too. The vault always
# holds those slots, empty while no rotation is in progress (rotator-cog
# ADR-0005), because a reference to a secret that does not exist is
# refused.

locals {
  machine_keys = [
    "CI_VALIDATOR_API_KEY",
    "CLAUDE_SESSION_API_KEY",
    "DB_OPS_API_KEY",
    "ECOSYSTEM_STANDARDS_API_KEY",
    "EVALUATOR_COG_API_KEY",
    "INFRA_APPLY_API_KEY",
    "MUSIC_CATALOG_COG_API_KEY",
    "MUSIC_HISTORY_COG_API_KEY",
    "OPS_NOTIFIER_API_KEY",
    "OWNER_CONSOLE_API_KEY",
    "REVIEWER_API_KEY",
    "ROTATOR_COG_API_KEY",
    "SONG_LOGGER_API_KEY",
    "TASK_AGENT_API_KEY",
    "TASK_MANAGER_COG_API_KEY",
    "TASK_MANAGER_SWEEP_API_KEY",
    "TASK_REFINER_COG_API_KEY",
    "TRANSCRIPTION_COG_API_KEY",
    "WATCHER_COG_API_KEY",
    "WIKI_CURATOR_COG_API_KEY",
    "WIKI_CURATOR_DEPLOY_API_KEY",
  ]

  api_kaianolevine_com = concat(
    [
      "ANTHROPIC_API_KEY",
      "AWS_REGION",
      "BREVO_API_KEY",
      "CLERK_ISSUER",
      "CLERK_JWKS_URL",
      "CONTACT_FROM_EMAIL",
      "CONTACT_TO_EMAIL",
      "CORS_ORIGINS",
      # The /task command's interactions endpoint: the application's id and
      # public key check each request, and only the owner in the task
      # channel may file. Settings, not secrets.
      "DISCORD_APPLICATION_ID",
      "DISCORD_OWNER_USER_ID",
      "DISCORD_PUBLIC_KEY",
      "DISCORD_TASK_CHANNEL_ID",
      "DISCORD_WEBHOOK_URL_ACTIVITY",
      "DISCORD_WEBHOOK_URL_DEFAULT",
      "DISCORD_WEBHOOK_URL_ERRORS",
      "DISCORD_WEBHOOK_URL_RUNS",
      "DOPPLER_WEBHOOK_SECRET",
      "DOPPLER_WEBHOOK_SECRET_PREVIOUS",
      "ENVIRONMENT",
      "EVALUATION_QUEUE_PRODUCER_KEY_ID",
      "EVALUATION_QUEUE_PRODUCER_SECRET",
      # FX Music's root: a file under it belongs to the fx library
      # (deejay-cog ADR-0009), so its links are checked against fx entries.
      "FX_LIBRARY_ROOT_FOLDER_ID",
      "GITHUB_ACTIONS_TOKEN",
      "GITHUB_DASHBOARD_TOKEN",
      "GITHUB_WEBHOOK_SECRET",
      "GITHUB_WEBHOOK_SECRET_PREVIOUS",
      "GOOGLE_CREDENTIALS_JSON",
      "LOGGING_LEVEL",
      "OPENAI_API_KEY",
      "RESUME_FILE_ID",
      "SENTRY_API_TOKEN",
      "SENTRY_DSN_APIS",
      "SENTRY_WEBHOOK_SECRET",
      "SIGNALS_APP_CLIENT_ID",
      "SIGNALS_APP_PRIVATE_KEY",
      "SIGNAL_CI_BRANCHES",
      "SPOTIPY_CLIENT_ID",
      "SPOTIPY_CLIENT_SECRET",
      "TIDAL_CLIENT_ID",
      "TIDAL_CLIENT_SECRET",
      "TURNSTILE_SECRET_KEY",
      # Bookings through YouCanBookMe: the key is a secret, the account id
      # (the Basic auth user name) a setting.
      "YOUCANBOOKME_ACCOUNT_ID",
      "YOUCANBOOKME_API_KEY",
      # Lesson payments: a restricted Stripe key, test mode in dev, and the
      # account's publishable key (a setting: public), handed to the browser.
      "STRIPE_BOOKING_API_KEY",
      "STRIPE_BOOKING_PUBLISHABLE_KEY",
      "KAIANO_API_BASE_URL",
    ],
    local.machine_keys,
    [for key in local.machine_keys : "${key}_PREVIOUS"],
  )

  api_deejaytools = [
    "AWS_REGION",
    "BREVO_API_KEY",
    "DEEJAYTOOLS_CLERK_ISSUER",
    "DEEJAYTOOLS_CLERK_JWKS_URL",
    "DEEJAYTOOLS_CORS_ORIGINS",
    # Its one machine caller's key, deejaytools-worker-cog's
    # (ecosystem-standards ADR-0020).
    "DEEJAYTOOLS_WORKER_COG_API_KEY",
    "DEEJAYTOOLS_WORKER_COG_API_KEY_PREVIOUS",
    "DISCORD_WEBHOOK_URL_ACTIVITY",
    "DISCORD_WEBHOOK_URL_ERRORS",
    "ENVIRONMENT",
    # Its own sending key (account.tf): it may enqueue
    # deejaytools-worker-cog's jobs and nothing else.
    "DEEJAYTOOLS_QUEUE_PRODUCER_KEY_ID",
    "DEEJAYTOOLS_QUEUE_PRODUCER_SECRET",
    # The key it shared with api-kaianolevine-com, read until its release
    # that reads the one above is in production.
    "EVALUATION_QUEUE_PRODUCER_KEY_ID",
    "EVALUATION_QUEUE_PRODUCER_SECRET",
    "FEEDBACK_FROM_EMAIL",
    "FEEDBACK_TO_EMAIL",
    "GOOGLE_CREDENTIALS_JSON",
    "GOOGLE_DRIVE_PARENT_FOLDER_ID",
    "LOGGING_LEVEL",
    "SENTRY_DSN_APIS",
    "TICK_SECRET",
    "TICK_SECRET_PREVIOUS",
  ]

  db_ops_common = [
    "AWS_REGION",
    "DB_OPS_API_KEY",
    "ENVIRONMENT",
    "KAIANO_API_BASE_URL",
    "LOGGING_LEVEL",
    "SENTRY_DSN_COGS",
  ]

  db_ops_crons = {
    poller = [
      "DB_POLLER_AWS_ACCESS_KEY_ID",
      "DB_POLLER_AWS_SECRET_ACCESS_KEY",
      "DB_POLLER_DATABASE_URL_DEEJAYTOOLS",
      "DB_POLLER_DATABASE_URL_KAIANOLEVINE",
    ]
    backup = [
      "DB_BACKUP_AWS_ACCESS_KEY_ID",
      "DB_BACKUP_AWS_SECRET_ACCESS_KEY",
      "DB_BACKUP_BUCKET",
      "DB_BACKUP_DATABASE_URL_DEEJAYTOOLS",
      "DB_BACKUP_DATABASE_URL_KAIANOLEVINE",
      "HEALTHCHECKS_URL_DB_BACKUP",
    ]
    drill = [
      "DB_BACKUP_BUCKET",
      "DB_DRILL_AWS_ACCESS_KEY_ID",
      "DB_DRILL_AWS_SECRET_ACCESS_KEY",
      "DB_DRILL_DATABASE_URL_DEEJAYTOOLS",
      "DB_DRILL_DATABASE_URL_KAIANOLEVINE",
      "DB_DRILL_RAILWAY_TOKEN",
    ]
  }

  # Per project and config, the names it holds, each a reference to the
  # same name in the vault's config of the same environment.
  railway_configs = {
    "api-kaianolevine-com" = {
      # The Spotify re-auth and the TIDAL sign-in run against production only.
      prd = concat(local.api_kaianolevine_com, [
        "DOPPLER_SPOTIFY_WRITE_TOKEN",
        "SPOTIFY_OWNER_USER_ID",
        "DOPPLER_TIDAL_WRITE_TOKEN",
        "TIDAL_OWNER_USER_ID",
        # The project token its settings redeploy uses, production only.
        "RAILWAY_REDEPLOY_TOKEN",
        # music-history-cog's and music-catalog-cog's own runs channel
        # (deejay-cog-runs), production only. Their data changes have no
        # channel of their own and post in activity.
        "DEEJAY_COG_DISCORD_WEBHOOK_URL_RUNS",
      ])
      # Development's API address is suffixed _DEV (mini_app_polis.environment),
      # and the development-only machine is keyed here alone.
      dev = concat(local.api_kaianolevine_com, [
        "KAIANO_API_BASE_URL_DEV",
        "CONTRACT_SUITE_API_KEY",
        "CONTRACT_SUITE_API_KEY_PREVIOUS",
      ])
    }
    "api-deejaytools" = {
      prd = local.api_deejaytools
      dev = local.api_deejaytools
    }
    "db-ops" = merge(
      { prd = local.db_ops_common },
      { for cron, names in local.db_ops_crons : "prd_${cron}" => names },
      { dev = distinct(concat(local.db_ops_common, flatten(values(local.db_ops_crons)))) },
    )
  }
}

resource "doppler_environment" "railway" {
  for_each = {
    for pair in setproduct(keys(local.railway_configs), keys(local.environments)) :
    "${pair[0]}/${pair[1]}" => { project = pair[0], slug = pair[1] }
  }

  project          = local.project_names[each.value.project]
  slug             = each.value.slug
  name             = local.environments[each.value.slug]
  personal_configs = false
}

# db-ops' crons: each a branch of its prd, inheriting the root's names.
resource "doppler_config" "db_ops_cron" {
  for_each = local.db_ops_crons

  project     = doppler_environment.railway["db-ops/prd"].project
  environment = doppler_environment.railway["db-ops/prd"].slug
  name        = "prd_${each.key}"
}

locals {
  railway_references = flatten([
    for project, configs in local.railway_configs : [
      for config, names in configs : {
        project = project
        config  = config
        refs = {
          for name in names :
          name => { ref = "$${${lookup(local.vault_home, name, local.vault_settings)}.${split("_", config)[0]}.${name}}", visibility = null }
        }
      }
    ]
  ])
}

# Each Railway config's SETTINGS_ALLOWLIST: the comma-separated, sorted
# names it references in mini-app-polis-settings, derived from the
# references above. A db-ops cron's branch config adds its root's, which
# it inherits. Names only, so Terraform keeps it: it is not a secret, and
# the service logs a setting's value only when its name is here.
locals {
  railway_refs = { for set in local.railway_references : "${set.project}/${set.config}" => set.refs }

  railway_settings_allowlists = {
    for key, refs in local.railway_refs : key => join(",", sort([
      for name, held in merge(lookup(local.railway_refs, split("_", key)[0], {}), refs) : name
      if startswith(held.ref, "$${${local.vault_settings}.")
    ]))
  }
}

resource "doppler_secret" "settings_allowlist" {
  for_each = local.railway_settings_allowlists

  project    = local.project_names[split("/", each.key)[0]]
  config     = split("/", each.key)[1]
  name       = "SETTINGS_ALLOWLIST"
  value      = each.value
  visibility = "unmasked"

  depends_on = [doppler_environment.railway, doppler_config.db_ops_cron]
}

output "settings_allowlists" {
  description = "Per Railway project/config: its SETTINGS_ALLOWLIST, the names it references in mini-app-polis-settings. Names only."
  value       = local.railway_settings_allowlists
}

# Each settings vault name to the production Railway services that read it,
# written into api-kaianolevine-com's prd config as RAILWAY_SETTINGS_SERVICES.
# The API's Doppler webhook redeploys those services when the settings vault's
# prd config changes one of the names (Railway applies a variable only at the
# next deploy). A db-ops root config is read by all three crons, each of
# which also reads its own branch config. Names only, so Terraform keeps it.
locals {
  db_ops_services = [for cron in keys(local.db_ops_crons) : "db-${cron}"]

  railway_prd_services = {
    for key, refs in local.railway_refs : key => (
      key == "db-ops/prd" ? local.db_ops_services :
      startswith(key, "db-ops/prd_") ? ["db-${trimprefix(key, "db-ops/prd_")}"] :
      [split("/", key)[0]]
    )
    if split("/", key)[1] == "prd" || startswith(key, "db-ops/prd_")
  }

  railway_settings_services = {
    for name in distinct(flatten([
      for key, services in local.railway_prd_services : [
        for read, held in local.railway_refs[key] : read
        if startswith(held.ref, "$${${local.vault_settings}.")
      ]
    ])) :
    name => sort(distinct(flatten([
      for key, services in local.railway_prd_services : services
      if startswith(try(local.railway_refs[key][name].ref, ""), "$${${local.vault_settings}.")
    ])))
  }
}

resource "doppler_secret" "railway_settings_services" {
  project    = local.project_names["api-kaianolevine-com"]
  config     = "prd"
  name       = "RAILWAY_SETTINGS_SERVICES"
  value      = jsonencode(local.railway_settings_services)
  visibility = "unmasked"

  depends_on = [doppler_environment.railway]
}

output "railway_settings_services" {
  description = "Each settings vault name to the production Railway services that read it. Names only."
  value       = local.railway_settings_services
}
