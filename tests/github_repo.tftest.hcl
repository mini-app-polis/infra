# modules/github-repo: the fleet's shape by default, and a private
# repository without the public-only security settings or a production
# environment, and an archived one. Planned against a
# mocked provider, so it reads nothing from GitHub:
#
#   terraform init && terraform test

mock_provider "github" {}

run "public_repo_has_the_fleet_shape" {
  command = plan

  module {
    source = "./modules/github-repo"
  }

  variables {
    name = "example-cog"
  }

  assert {
    condition     = github_repository.this.visibility == "public" && github_repository.this.has_wiki == false
    error_message = "A repository is public with its wiki off by default."
  }

  assert {
    condition     = length(github_repository.this.security_and_analysis) == 1
    error_message = "A public repository has secret scanning and push protection declared."
  }

  assert {
    condition     = github_repository.this.archived == false
    error_message = "A repository is not archived by default."
  }

  assert {
    condition     = length(github_branch.dev) == 1 && github_branch_default.this.branch == "main"
    error_message = "A repository has main as default branch and a dev branch."
  }

  assert {
    condition     = github_workflow_repository_permissions.this.default_workflow_permissions == "write" && github_workflow_repository_permissions.this.can_approve_pull_request_reviews
    error_message = "Workflows can write and open pull requests by default."
  }

  assert {
    condition     = length(github_repository_ruleset.protect_main) == 1 && github_repository_ruleset.protect_main[0].rules[0].deletion && github_repository_ruleset.protect_main[0].rules[0].non_fast_forward
    error_message = "A repository carries protect-main: no deletion and no force-push on the default branch."
  }

  assert {
    condition     = length(github_repository_environment.production) == 1 && github_repository_environment.production[0].environment == "production" && github_repository_environment.production[0].deployment_branch_policy[0].custom_branch_policies && !github_repository_environment.production[0].deployment_branch_policy[0].protected_branches
    error_message = "A repository has a production environment limited to named branches by default."
  }

  assert {
    condition     = length(github_repository_environment_deployment_policy.main) == 1 && github_repository_environment_deployment_policy.main[0].branch_pattern == "main"
    error_message = "The production environment deploys from main only."
  }

  assert {
    condition     = length(github_repository_environment.production[0].reviewers) == 0
    error_message = "The production environment has no required reviewers: the merge into main is the approval."
  }
}

run "private_repo_has_no_public_only_settings" {
  command = plan

  module {
    source = "./modules/github-repo"
  }

  variables {
    name                   = "example-private"
    visibility             = "private"
    dev_branch             = false
    protect_main           = false
    production_environment = false
  }

  assert {
    condition     = length(github_repository.this.security_and_analysis) == 0
    error_message = "A private repository declares no secret scanning (not available on the free plan)."
  }

  assert {
    condition     = length(github_branch.dev) == 0
    error_message = "dev_branch = false declares no dev branch."
  }

  assert {
    condition     = length(github_repository_environment.production) == 0 && length(github_repository_environment_deployment_policy.main) == 0
    error_message = "production_environment = false declares no environment and no branch policy."
  }
}

run "archived_repo_is_archived" {
  command = plan

  module {
    source = "./modules/github-repo"
  }

  variables {
    name     = "example-retired"
    archived = true
  }

  assert {
    condition     = github_repository.this.archived && github_repository.this.archive_on_destroy
    error_message = "archived = true archives the repository; a destroy would archive it too, never delete it."
  }

  assert {
    condition     = github_repository.this.security_and_analysis[0].secret_scanning_push_protection[0].status == "disabled"
    error_message = "An archived repository declares push protection off, as GitHub leaves it."
  }
}
