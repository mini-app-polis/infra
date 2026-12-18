terraform {
  required_version = ">= 1.11"

  required_providers {
    doppler = {
      source  = "DopplerHQ/doppler"
      version = "~> 1.0"
    }
  }
}

# The token comes from DOPPLER_TOKEN in the environment: in CI, a short-lived
# token of the infra-doppler service account that
# .github/workflows/doppler.yml trades GitHub's OIDC token for (oidc.tf); on
# the workstation, the owner's own CLI login. See README.md, "Doppler layout".
provider "doppler" {}
