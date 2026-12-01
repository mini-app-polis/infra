# The organisation's rulesets (organisation rulesets need GitHub Team, which
# the organisation is on). pipeline-main holds the default branch of every
# repository on the canonical pipeline (../modules/pipeline-ruleset), read
# from the pipeline's settings on mini-app-polis/.github's main branch: a
# repository is held from the first apply after it is added to
# `on_pipeline` there. Repositories the root declares without the
# protect-main ruleset (wcs-wiki: private, no CI) are never held, even
# under "all".
#
# A root of its own because GitHub serves an organisation ruleset, even to
# read, only to a token with the organisation's Administration write
# permission: in the main root every pull request's plan would need the
# write App. This root is planned and applied by the apply job alone.

data "terraform_remote_state" "infra" {
  backend = "s3"
  config = {
    bucket = "mini-app-polis-tfstate-400200465748"
    key    = "infra.tfstate"
    region = "us-east-1"
  }
}

data "github_repository" "pipeline" {
  name = ".github"
}

data "github_repository_file" "pipeline_settings" {
  repository = ".github"
  branch     = "main"
  file       = "pipeline.yaml"
}

module "pipeline_ruleset" {
  source = "../modules/pipeline-ruleset"

  pipeline_settings      = data.github_repository_file.pipeline_settings.content
  pipeline_repository_id = data.github_repository.pipeline.repo_id
  excluded_repositories  = data.terraform_remote_state.infra.outputs.pipeline_ruleset.excluded_repositories
  bypass_app_ids         = data.terraform_remote_state.infra.outputs.pipeline_ruleset.bypass_app_ids
}

# The ruleset was made by the main root, whose state for it was removed by
# hand (terraform state rm); this takes it over as it stands. Once applied
# it is a no-op, and it goes in the next change here: an import block whose
# target the configuration no longer declares (an empty on_pipeline) is an
# error.
import {
  to = module.pipeline_ruleset.github_organization_ruleset.this[0]
  id = "28501953"
}
