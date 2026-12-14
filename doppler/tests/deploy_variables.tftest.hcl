# Which repository's GitHub sync carries each Lambda function's deploy
# variables: music-catalog-cog's three functions (fingerprint, library,
# intake) deploy from music-catalog-cog, and deejay-cog keeps only its own
# worker's. Planned against a mocked provider and the root's outputs
# stubbed, so it reads nothing from Doppler or S3:
#
#   terraform -chdir=doppler init -backend=false && terraform -chdir=doppler test

mock_provider "doppler" {}

override_data {
  target = data.terraform_remote_state.infra
  values = {
    outputs = {
      doppler_consumers = {
        "deejay-cog"        = { DEEJAY_COG_API_KEY = "DEEJAY_COG_API_KEY" }
        "music-catalog-cog" = { MUSIC_CATALOG_COG_API_KEY = "MUSIC_CATALOG_COG_API_KEY" }
      }
      cogs = {
        deejay = {
          AWS_DEPLOY_ROLE_ARN = "arn:aws:iam::123456789012:role/deejay-ci-deploy"
          AWS_FUNCTION_NAME   = "deejay-worker"
        }
      }
      deejay_fingerprint = {
        AWS_DEPLOY_ROLE_ARN = "arn:aws:iam::123456789012:role/deejay-fingerprint-ci-deploy"
        AWS_FUNCTION_NAME   = "deejay-fingerprint-worker"
      }
      deejay_library = {
        AWS_DEPLOY_ROLE_ARN = "arn:aws:iam::123456789012:role/deejay-library-ci-deploy"
        AWS_FUNCTION_NAME   = "deejay-library-worker"
      }
      deejay_intake = {
        AWS_DEPLOY_ROLE_ARN = "arn:aws:iam::123456789012:role/deejay-intake-ci-deploy"
        AWS_FUNCTION_NAME   = "deejay-intake-worker"
      }
      ci_roles = {}
      watcher = {
        AWS_DEPLOY_ROLE_ARN = "arn:aws:iam::123456789012:role/watcher-deploy"
        AWS_FUNCTION_NAME   = "watcher-worker"
      }
    }
  }
}

run "music_catalog_functions_deploy_from_music_catalog_cog" {
  command = plan

  assert {
    condition = alltrue([
      for name in ["FINGERPRINT", "LIBRARY", "INTAKE"] :
      contains(keys(doppler_secret.github), "music-catalog-cog/AWS_${name}_DEPLOY_ROLE_ARN") &&
      contains(keys(doppler_secret.github), "music-catalog-cog/AWS_${name}_FUNCTION_NAME")
    ])
    error_message = "music-catalog-cog's sync lacks a deploy variable of its fingerprint, library or intake function."
  }

  assert {
    condition     = doppler_secret.github["music-catalog-cog/AWS_LIBRARY_DEPLOY_ROLE_ARN"].value == "arn:aws:iam::123456789012:role/deejay-library-ci-deploy" && doppler_secret.github["music-catalog-cog/AWS_LIBRARY_DEPLOY_ROLE_ARN"].project == "music-catalog-cog"
    error_message = "music-catalog-cog's AWS_LIBRARY_DEPLOY_ROLE_ARN is not the library function's deploy role, in its own project."
  }

  assert {
    condition     = length([for key in keys(doppler_secret.github) : key if startswith(key, "deejay-cog/AWS_FINGERPRINT_") || startswith(key, "deejay-cog/AWS_LIBRARY_") || startswith(key, "deejay-cog/AWS_INTAKE_")]) == 0
    error_message = "deejay-cog's sync still carries a deploy variable of a function music-catalog-cog deploys."
  }

  assert {
    condition     = doppler_secret.github["deejay-cog/AWS_FUNCTION_NAME"].value == "deejay-worker"
    error_message = "deejay-cog's sync lost its own worker's deploy variables."
  }

  assert {
    condition     = !contains(keys(doppler_secret.github), "music-catalog-cog/AWS_DEPLOY_ROLE_ARN")
    error_message = "music-catalog-cog has no function by its own name, so no AWS_DEPLOY_ROLE_ARN."
  }

  assert {
    condition     = doppler_secrets_sync_aws_parameter_store.consumer["music-catalog-cog"].path == "/mini-app-polis/music-catalog-cog/prd/"
    error_message = "music-catalog-cog's project does not sync to its own Parameter Store prefix, where its functions read."
  }
}
