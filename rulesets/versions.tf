terraform {
  required_version = ">= 1.11"

  required_providers {
    github = {
      source  = "integrations/github"
      version = "~> 6.0"
    }
  }
}

# The token comes from GITHUB_TOKEN in the environment: an installation
# token of the infra-write App, in the apply job only (see
# .github/workflows/terraform.yml).
provider "github" {
  owner = "mini-app-polis"
}
