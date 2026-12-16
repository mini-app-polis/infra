# Doppler's layout: a project per consumer, holding only what that consumer
# reads, each value a reference into the one place it is edited.
#
# The vault is two projects, each with prd and dev (vault_split.tf):
# mini-app-polis-secrets holds what rotator-cog rotates, and
# mini-app-polis-settings every other value. Every value is edited there,
# once. A consumer's project holds references to them
# (${mini-app-polis-secrets.prd.NAME}, ${mini-app-polis-settings.prd.NAME}),
# under the names its code reads, and its syncs carry only those; which of
# the two a name is in is local.vault_home's to say. A change in the vault
# re-syncs every config that references it. The values kept outside it
# are Spotify's and TIDAL's refresh tokens (spotify.tf, tidal.tf).
#
# Terraform owns the projects and the syncs, never a secret: a
# doppler_secret resource keeps the value it resolves to in state, so the
# references are written by scripts/doppler_references.py from the
# `references` output instead (README.md, "Doppler layout").

locals {
  # Connections are made once, in the dashboard (Integrations); these are
  # their ids, which are not secrets.
  parameter_store_connection = "4b4a84c2-b695-4f88-8526-797cd5e06d66"

  environments = {
    dev = "Development"
    prd = "Production"
  }

  # A cog repository no function deploys from yet, or any longer
  # (ecosystem-standards ADR-0020): its project, configs and syncs are kept,
  # holding only its machine key. Once a function deploys from it, the
  # root's outputs name its project, and their names take its place here.
  # An archived repository's project goes with it.
  cogs_without_function = {}

  # The Lambda workers, from the root's outputs: each worker's project and
  # the vault name behind each name its code reads.
  workers = merge(local.cogs_without_function, data.terraform_remote_state.infra.outputs.doppler_consumers)

  # What a worker's dev config adds for local runs, where the function's
  # own environment (ENVIRONMENT, KAIANO_API_BASE_URL) is not there. Outside
  # production the API client reads KAIANO_API_BASE_URL_DEV instead.
  worker_dev_extras = {
    ENVIRONMENT             = "ENVIRONMENT"
    KAIANO_API_BASE_URL     = "KAIANO_API_BASE_URL"
    KAIANO_API_BASE_URL_DEV = "KAIANO_API_BASE_URL_DEV"
  }

  # What one worker's dev config adds for its local runs alone: names its
  # local entry point reads that the function never does, so they are in
  # neither its SSM names nor its prd config.
  worker_local_extras = {
    # `python -m task_refiner_cog` reads the task, or the board, from Asana.
    "task-refiner-cog" = {
      ASANA_ACCESS_TOKEN     = "ASANA_ACCESS_TOKEN"
      ASANA_INBOX_PROJECT_ID = "ASANA_INBOX_PROJECT_ID"
    }
  }

  # What a worker's prd config adds for a local command against production
  # (`doppler run --config prd`): the function's own environment again. The
  # function never loads these from Parameter Store; it has them already.
  worker_prd_extras = {
    ENVIRONMENT         = "ENVIRONMENT"
    KAIANO_API_BASE_URL = "KAIANO_API_BASE_URL"
  }

  # Every project whose prd config syncs to Parameter Store, under
  # /mini-app-polis/<project>/prd/: the workers, and the root itself,
  # which reads the alert address its budget and alarms email (account.tf).
  parameter_store_consumers = merge(
    {
      for project, names in local.workers : project => {
        description = "${project}'s Lambda worker"
        prd         = merge(names, local.worker_prd_extras)
        dev         = merge(names, local.worker_dev_extras, lookup(local.worker_local_extras, project, {}))
      }
    },
    {
      infra = {
        description = "infra's own reads"
        prd         = { CONTACT_TO_EMAIL = "CONTACT_TO_EMAIL" }
        dev         = {}
      }
    },
  )
}

data "terraform_remote_state" "infra" {
  backend = "s3"
  config = {
    bucket = "mini-app-polis-tfstate-400200465748"
    key    = "infra.tfstate"
    region = "us-east-1"
  }
}

# ── Consumers that read Parameter Store ──────────────────────────────────

moved {
  from = doppler_project.worker
  to   = doppler_project.consumer
}

moved {
  from = doppler_environment.worker
  to   = doppler_environment.consumer
}

moved {
  from = doppler_secrets_sync_aws_parameter_store.worker
  to   = doppler_secrets_sync_aws_parameter_store.consumer
}

resource "doppler_project" "consumer" {
  for_each = local.parameter_store_consumers

  name        = each.key
  description = "${each.value.description}: references into ${local.vault_secrets} and ${local.vault_settings}, under the names its code reads. Layout in mini-app-polis/infra doppler/."
}

# A project made through the API has no environments, so no configs. Each
# environment's root config is named for its slug: prd syncs to AWS, dev is
# for local runs, and also syncs to AWS for a worker with a development
# function (consumer_dev).
resource "doppler_environment" "consumer" {
  for_each = {
    for pair in setproduct(keys(doppler_project.consumer), keys(local.environments)) :
    "${pair[0]}/${pair[1]}" => { project = pair[0], slug = pair[1] }
  }

  project          = doppler_project.consumer[each.value.project].name
  slug             = each.value.slug
  name             = local.environments[each.value.slug]
  personal_configs = false
}

# prd to the project's own prefix, one parameter per secret, which only
# that consumer is granted. Doppler adds DOPPLER_CONFIG, DOPPLER_ENVIRONMENT
# and DOPPLER_PROJECT beside them; nothing reads those. Removing a consumer
# removes its parameters with it.
resource "doppler_secrets_sync_aws_parameter_store" "consumer" {
  for_each = doppler_project.consumer

  integration = local.parameter_store_connection
  project     = each.value.name
  config      = doppler_environment.consumer["${each.key}/prd"].slug

  region        = "us-east-1"
  path          = "/mini-app-polis/${each.value.name}/prd/"
  secure_string = true

  delete_behavior = "delete_from_target"
}

# dev to the project's own dev prefix, for a worker with a development
# function (the root's development_cogs): that function loads its
# parameters from /mini-app-polis/<project>/dev/. Every other dev config
# stays for local runs only.
resource "doppler_secrets_sync_aws_parameter_store" "consumer_dev" {
  for_each = toset([for cog in local.root.development_cogs : cog.doppler_project])

  integration = local.parameter_store_connection
  project     = doppler_project.consumer[each.key].name
  config      = doppler_environment.consumer["${each.key}/dev"].slug

  region        = "us-east-1"
  path          = "/mini-app-polis/${each.key}/dev/"
  secure_string = true

  delete_behavior = "delete_from_target"
}

# ── References, written by scripts/doppler_references.py ─────────────────

locals {
  # Every config's references, one entry per config: the Parameter Store
  # consumers' prd and dev here, GitHub's in github.tf and Railway's in
  # railway.tf.
  reference_sets = concat(
    flatten([
      for project, consumer in local.parameter_store_consumers : [
        for config in keys(local.environments) : {
          project = project
          config  = config
          refs = {
            for name, source in consumer[config] :
            name => {
              ref        = contains(keys(local.own_project), source) ? "$${${local.own_project[source]}.prd.${source}}" : "$${${lookup(local.vault_home, source, local.vault_settings)}.${config}.${source}}"
              visibility = null
            }
          }
        }
      ]
    ]),
    local.github_references,
    local.railway_references,
    local.local_dev_references,
    local.owner_session_references,
  )
}

output "references" {
  description = "Per project and config: each secret name → the reference it holds, and its visibility when set. scripts/doppler_references.py writes these."
  value = {
    for project in distinct([for set in local.reference_sets : set.project]) : project => {
      for set in local.reference_sets : set.config => set.refs if set.project == project
    }
  }
}
