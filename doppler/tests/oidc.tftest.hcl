# The Doppler identities infra's workflows trade GitHub OIDC tokens for
# (oidc.tf): each trusts only this repository, by its immutable ids, the
# admin one only in the production environment, and both reach the
# workflows as Actions variables. Planned against a mocked provider and the
# root's outputs stubbed, so it reads nothing from Doppler or S3:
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

run "doppler_oidc_identities" {
  command = plan

  assert {
    condition = anytrue([
      for c in doppler_service_account_identity.infra_doppler_github.config_oidc[0].claims :
      c.key == "sub" && c.values == toset(["repo:mini-app-polis@270520182/infra@1385980329:environment:production"])
    ])
    error_message = "The admin identity trusts something other than infra's production environment."
  }

  assert {
    condition = alltrue([
      for c in doppler_service_account_identity.infra_pages_read_github.config_oidc[0].claims :
      c.key != "sub" || alltrue([for v in c.values : startswith(v, "repo:mini-app-polis@270520182/infra@1385980329:")])
    ])
    error_message = "The Pages identity trusts a repository other than infra."
  }

  assert {
    condition = alltrue([
      for identity in [doppler_service_account_identity.infra_doppler_github, doppler_service_account_identity.infra_pages_read_github] :
      anytrue([for c in identity.config_oidc[0].claims : c.key == "aud" && c.values == toset(["https://api.doppler.com"])])
    ])
    error_message = "An identity accepts an audience other than Doppler's."
  }

  assert {
    condition     = doppler_project_member_service_account.infra_pages_read.role == "viewer" && doppler_project_member_service_account.infra_pages_read.environments == toset(["prd"])
    error_message = "The Pages account can do more than read mini-app-polis-pages / prd."
  }

  assert {
    condition     = doppler_service_account.infra_pages_read.workplace_role == "no_access"
    error_message = "The Pages account has a workplace role."
  }

  assert {
    condition     = alltrue([for name in ["DOPPLER_TERRAFORM_IDENTITY", "DOPPLER_PAGES_IDENTITY"] : contains(keys(doppler_secret.github), "infra/${name}")])
    error_message = "An identity does not reach infra's Actions variables."
  }

  assert {
    condition = (
      doppler_service_account_identity.rotator_aws.config_oidc[0].discovery_url == "https://00000000-0000-0000-0000-000000000000.tokens.sts.global.api.aws"
      && anytrue([for c in doppler_service_account_identity.rotator_aws.config_oidc[0].claims : c.key == "sub" && c.values == toset(["arn:aws:iam::123456789012:role/rotator-worker"])])
      && anytrue([for c in doppler_service_account_identity.rotator_aws.config_oidc[0].claims : c.key == "aud" && c.values == toset(["https://api.doppler.com"])])
    )
    error_message = "The rotator identity trusts something other than the account's STS issuer for the rotator worker's role."
  }

  assert {
    condition     = doppler_project_member_service_account.rotator.project == "mini-app-polis-secrets" && doppler_project_member_service_account.rotator.environments == toset(["prd", "dev"]) && doppler_service_account.rotator.workplace_role == "no_access"
    error_message = "The rotator account reaches more than mini-app-polis-secrets prd and dev."
  }

  assert {
    condition     = doppler_secret.rotator_identity.project == "rotator-cog" && doppler_secret.rotator_identity.config == "prd" && doppler_secret.rotator_identity.name == "ROTATOR_DOPPLER_IDENTITY"
    error_message = "The rotator identity's id does not reach the worker's parameter."
  }
}
