# Each Railway config's SETTINGS_ALLOWLIST (railway.tf): a setting's name is
# in it, a secret's never, a db-ops cron's includes what it inherits from
# its root, and it holds names only. Planned against a mocked provider and
# the root's outputs stubbed, so it reads nothing from Doppler or S3:
#
#   terraform -chdir=doppler init -backend=false && terraform -chdir=doppler test

mock_provider "doppler" {}

# deejaytools-com's project is imported (github.tf), and a mocked provider
# cannot import: the test stands it in.
override_resource {
  target = doppler_project.repository["deejaytools-com"]
}

override_data {
  target = data.terraform_remote_state.infra
  values = {
    outputs = {
      doppler_consumers = {}
      cogs              = {}
      ci_roles          = {}
      development_cogs  = {}
      rotator_doppler_oidc = {
        issuer   = "https://00000000-0000-0000-0000-000000000000.tokens.sts.global.api.aws"
        audience = "https://api.doppler.com"
        role_arn = "arn:aws:iam::123456789012:role/rotator-worker"
      }
      watcher = {
        AWS_DEPLOY_ROLE_ARN = "arn:aws:iam::123456789012:role/watcher-deploy"
        AWS_FUNCTION_NAME   = "watcher-worker"
      }
    }
  }
}

run "railway_settings_allowlists" {
  command = plan

  assert {
    condition     = contains(split(",", output.settings_allowlists["api-kaianolevine-com/prd"]), "CORS_ORIGINS")
    error_message = "A setting api-kaianolevine-com reads is missing from its SETTINGS_ALLOWLIST."
  }

  assert {
    condition     = !contains(split(",", output.settings_allowlists["api-kaianolevine-com/prd"]), "ANTHROPIC_API_KEY")
    error_message = "A secret is in api-kaianolevine-com's SETTINGS_ALLOWLIST."
  }

  assert {
    condition     = alltrue([for name in ["DB_BACKUP_BUCKET", "LOGGING_LEVEL"] : contains(split(",", output.settings_allowlists["db-ops/prd_backup"]), name)])
    error_message = "db-ops' backup cron's SETTINGS_ALLOWLIST lacks its own or its root's settings."
  }

  assert {
    condition     = alltrue([for list in values(output.settings_allowlists) : length(setintersection(toset(split(",", list)), toset(jsondecode(file("vault_secret_names.tf.json")).locals.vault_secret_names))) == 0])
    error_message = "A name in mini-app-polis-secrets is in a SETTINGS_ALLOWLIST."
  }

  assert {
    condition     = alltrue([for list in values(output.settings_allowlists) : alltrue([for name in split(",", list) : can(regex("^[A-Z][A-Z0-9_]*$", name))])])
    error_message = "A SETTINGS_ALLOWLIST holds something other than names."
  }

  assert {
    condition     = alltrue([for list in values(output.settings_allowlists) : join(",", sort(split(",", list))) == list])
    error_message = "A SETTINGS_ALLOWLIST is not sorted."
  }

  assert {
    condition     = doppler_secret.settings_allowlist["db-ops/prd_backup"].config == "prd_backup"
    error_message = "db-ops' backup cron's SETTINGS_ALLOWLIST is not in its own branch config."
  }
}

# RAILWAY_SETTINGS_SERVICES (railway.tf): each settings vault name to the
# production services that read it, which the API redeploys when the
# settings vault's prd config changes the name.
run "railway_settings_services" {
  command = plan

  assert {
    condition     = contains(output.railway_settings_services["CORS_ORIGINS"], "api-kaianolevine-com")
    error_message = "A setting api-kaianolevine-com reads does not name it."
  }

  assert {
    condition     = toset(output.railway_settings_services["DB_BACKUP_BUCKET"]) == toset(["db-backup", "db-drill"])
    error_message = "The backup bucket's setting names services other than the backup and the restore drill, the two crons that read it."
  }

  assert {
    condition     = alltrue([for cron in ["db-backup", "db-drill", "db-poller"] : contains(output.railway_settings_services["LOGGING_LEVEL"], cron)])
    error_message = "A setting db-ops' root holds does not name every cron that inherits it."
  }

  assert {
    condition     = length(setintersection(toset(keys(output.railway_settings_services)), toset(jsondecode(file("vault_secret_names.tf.json")).locals.vault_secret_names))) == 0
    error_message = "A name in mini-app-polis-secrets is in RAILWAY_SETTINGS_SERVICES."
  }

  assert {
    condition     = alltrue([for name, services in output.railway_settings_services : !contains(services, "api-kaianolevine-com") || !endswith(name, "_DEV")])
    error_message = "A development-only setting names a production service."
  }

  assert {
    condition     = doppler_secret.railway_settings_services.config == "prd" && doppler_secret.railway_settings_services.name == "RAILWAY_SETTINGS_SERVICES"
    error_message = "RAILWAY_SETTINGS_SERVICES is not in api-kaianolevine-com's prd config."
  }
}
