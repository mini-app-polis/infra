terraform {
  required_version = ">= 1.11"

  required_providers {
    doppler = {
      source  = "DopplerHQ/doppler"
      version = "~> 1.0"
    }
  }
}

# The token comes from DOPPLER_TOKEN in the environment: in CI,
# DOPPLER_TOKEN_TERRAFORM, a production environment secret only
# .github/workflows/doppler.yml reads; on the workstation, the owner's own
# CLI login. See README.md, "Doppler layout".
provider "doppler" {}
