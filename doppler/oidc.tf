# Doppler access by OIDC, in place of stored Doppler tokens. A workload asks
# its platform for an OIDC token with the audience below, and Doppler's
# /v3/auth/oidc trades it for a short-lived token of the identity whose
# claims it matches.
#
# From this repository's GitHub Actions, which read each identity's id from
# an Actions variable (github.tf, the infra target's literals):
#
#   infra-doppler (admin, made by hand)  manages every project, config and
#     sync: doppler.yml's apply, only in the `production` environment.
#   infra-pages-read                     reads mini-app-polis-pages / prd,
#     the Pages sites' public build values the root's plans and applies read.
#
# The subject is pinned to this repository by its immutable ids, as the AWS
# roles are (ci.tf): a repository recreated under the same name gets a new
# id and matches nothing here.
#
# From AWS, by the account's outbound identity federation (account.tf):
#
#   rotator  reads and writes mini-app-polis-secrets / prd and dev, the
#     values rotator-cog rotates, from the rotator worker's role alone.

locals {
  github_oidc_issuer    = "https://token.actions.githubusercontent.com"
  doppler_oidc_audience = "https://api.doppler.com"
  infra_github_sub      = "repo:mini-app-polis@270520182/infra@1385980329"

  # Made in the dashboard before Terraform managed Doppler; its slug is not a
  # secret.
  infra_doppler_slug = "0fb38936-cdd0-4085-b56a-8d6eda15e9e5"

  # Tokens last long enough for one doppler.yml run, the slowest user.
  doppler_oidc_ttl_seconds = 1800
}

resource "doppler_service_account_identity" "infra_doppler_github" {
  service_account_slug = local.infra_doppler_slug
  name                 = "infra GitHub Actions, production environment"
  ttl_seconds          = local.doppler_oidc_ttl_seconds

  config_oidc {
    discovery_url = local.github_oidc_issuer
    claims_type   = "exact"
    claims {
      key    = "aud"
      values = [local.doppler_oidc_audience]
    }
    claims {
      key    = "sub"
      values = ["${local.infra_github_sub}:environment:production"]
    }
  }
}

resource "doppler_service_account" "infra_pages_read" {
  name           = "infra-pages-read"
  workplace_role = "no_access"
}

resource "doppler_project_member_service_account" "infra_pages_read" {
  project              = "mini-app-polis-pages"
  service_account_slug = doppler_service_account.infra_pages_read.slug
  role                 = "viewer"
  environments         = ["prd"]
}

resource "doppler_service_account_identity" "infra_pages_read_github" {
  service_account_slug = doppler_service_account.infra_pages_read.slug
  name                 = "infra GitHub Actions"
  ttl_seconds          = local.doppler_oidc_ttl_seconds

  config_oidc {
    discovery_url = local.github_oidc_issuer
    claims_type   = "exact"
    claims {
      key    = "aud"
      values = [local.doppler_oidc_audience]
    }
    # Every job that plans or applies the root: pull requests, pushes to dev
    # and main, the nightly drift check on main, and the apply in production.
    claims {
      key = "sub"
      values = [
        "${local.infra_github_sub}:pull_request",
        "${local.infra_github_sub}:ref:refs/heads/dev",
        "${local.infra_github_sub}:ref:refs/heads/main",
        "${local.infra_github_sub}:environment:production",
      ]
    }
  }
}

# The rotator: STS signs a token naming the worker's role (sub, its role
# ARN) for Doppler's audience, and this identity trusts the account's issuer
# for that role alone. Its id reaches the worker through the rotator-cog
# project's prd config, whose sync puts it in Parameter Store (the root's
# cogs.tf, rotator_doppler_identity_parameter); not a secret.
resource "doppler_service_account" "rotator" {
  name           = "rotator"
  workplace_role = "no_access"
}

resource "doppler_project_member_service_account" "rotator" {
  project              = local.vault_secrets
  service_account_slug = doppler_service_account.rotator.slug
  role                 = "collaborator"
  environments         = ["prd", "dev"]
}

resource "doppler_service_account_identity" "rotator_aws" {
  service_account_slug = doppler_service_account.rotator.slug
  name                 = "rotator worker, AWS STS"
  # A rotation's job runs up to Lambda's 15 minutes; a token is traded per job.
  ttl_seconds = local.doppler_oidc_ttl_seconds

  config_oidc {
    discovery_url = local.root.rotator_doppler_oidc.issuer
    claims_type   = "exact"
    claims {
      key    = "aud"
      values = [local.root.rotator_doppler_oidc.audience]
    }
    claims {
      key    = "sub"
      values = [local.root.rotator_doppler_oidc.role_arn]
    }
  }
}

resource "doppler_secret" "rotator_identity" {
  project = "rotator-cog"
  config  = "prd"
  name    = "ROTATOR_DOPPLER_IDENTITY"
  value   = doppler_service_account_identity.rotator_aws.slug
}

output "doppler_oidc_identities" {
  description = "The Doppler identities this repository's workflows trade GitHub OIDC tokens for, as the Actions variables that carry them."
  value = {
    DOPPLER_TERRAFORM_IDENTITY = doppler_service_account_identity.infra_doppler_github.slug
    DOPPLER_PAGES_IDENTITY     = doppler_service_account_identity.infra_pages_read_github.slug
  }
}
