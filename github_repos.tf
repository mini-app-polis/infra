# Every repository in mini-app-polis that is not a cog, in the shape
# modules/github-repo declares. A cog's repository is created and held by
# its module block in cogs.tf, or here when it was declared before its first function. The list was read from the GitHub API
# (GET /orgs/mini-app-polis/repos) when these were first imported,
# 2026-11-03; a repository created since is added here or, for a cog,
# comes with its module block.
#
# Each entry is the module's defaults (the fleet's shape) plus the ways
# that repository differs from it. A read-only default workflow token is a
# deliberate difference, not drift: those repositories' workflows ask for
# write where they need it, and narrowing a token is never a regression. wcs-wiki is private, so it
# has no secret scanning or push protection (not available on a private
# repository on the free plan), nor a ruleset. It and .github have no dev
# branch, and no `production` environment: wcs-wiki has no CI, and
# .github's profile deploys nothing. infra's environment was set up by hand
# with no administrator bypass of the apply's branch policy, and keeps
# that. A change reaches infra's main only once its plan has passed
# (main_required_checks): the plan is where an unlabelled destroy is
# refused. The pull request itself is required by the organisation's
# pipeline-main ruleset (rulesets/).

locals {
  # The promote GitHub App (mini-app-polis-promote), by its numeric App ID.
  promote_app_id = 5111724

  # The apply's own App (mini-app-polis-infra-write), by its numeric App ID.
  # It bypasses pipeline-main so the first commit of a repository it
  # creates with auto_init can land: an empty repository has no pipeline to
  # satisfy the ruleset's required workflow. It gives nothing away, since
  # the App's organisation Administration write can edit the ruleset itself.
  infra_write_app_id = 5598882

  github_repos = {
    # The pipeline's own repository: changes land on dev like the rest of
    # the fleet, and main takes them by pull request with its CI passing;
    # the release pushes its version commit as the promote App, the one
    # bypass.
    ".github" = {
      main_requires_pull_request = true
      # Its ci.yml calls its own pipeline (profile shared-workflows), so
      # each check is named under the pipeline job.
      main_required_checks = [
        "pipeline / stages / security / secret scan",
        "pipeline / stages / security / dependency audit (python)",
        "pipeline / stages / security / static analysis",
        "pipeline / stages / security / sbom",
        # self-test.yml's gate: workflow static analysis, the release
        # tooling's audit and every profile's fixture.
        "pipeline / self-test / gate",
      ]
      main_bypass_app_ids = [local.promote_app_id]
      # Its profile deploys nothing: no job runs in a production
      # environment.
      production_environment = false
    }
    "api-deejaytools"      = {}
    "api-kaianolevine-com" = { default_workflow_permissions = "read" }
    "common-python-utils"  = {}
    "db-ops"               = {}
    # A cog's repository whose last function moved to music-history-cog
    # (ecosystem-standards ADR-0020): held here again, as it was before its
    # function's block took it, and archived.
    "deejay-cog"      = { default_workflow_permissions = "read", archived = true }
    "deejaytools-com" = {}
    # A cog's repository declared before any function deployed from it
    # (ecosystem-standards ADR-0020), and still held here: its function's
    # block (cogs.tf, module.deejaytools_worker) names it by id.
    "deejaytools-worker-cog" = { default_workflow_permissions = "read", auto_init = true }
    "ecosystem-standards"    = {}
    "identity"               = {}
    "infra"                  = { production_admins_bypass = false, main_required_checks = ["pipeline / stages / plan"] }
    "kwalla-dance"           = {}
    # deejay-cog's successors (ecosystem-standards ADR-0020), declared before
    # any function deployed from them, and still held here. music-catalog-cog's
    # functions (cogs.tf, module.deejay_fingerprint, module.deejay_library,
    # module.deejay_intake) name it by id, and music-history-cog's
    # (module.deejay) names it.
    "music-catalog-cog"      = { default_workflow_permissions = "read", auto_init = true }
    "music-history-cog"      = { default_workflow_permissions = "read", auto_init = true }
    "wcs-wiki"               = { visibility = "private", dev_branch = false, protect_main = false, production_environment = false }
    "website-astro-landing"  = { default_workflow_permissions = "read" }
    "website-astro-software" = { default_workflow_permissions = "read" }
    "website-astro-wcs"      = { default_workflow_permissions = "read" }
    "website-astro-wcsmn"    = {}
  }
}

module "github_repo" {
  source   = "./modules/github-repo"
  for_each = local.github_repos

  name                         = each.key
  visibility                   = lookup(each.value, "visibility", "public")
  archived                     = lookup(each.value, "archived", false)
  auto_init                    = lookup(each.value, "auto_init", false)
  dev_branch                   = lookup(each.value, "dev_branch", true)
  has_wiki                     = lookup(each.value, "has_wiki", false)
  default_workflow_permissions = lookup(each.value, "default_workflow_permissions", "write")
  protect_main                 = lookup(each.value, "protect_main", true)
  main_requires_pull_request   = lookup(each.value, "main_requires_pull_request", false)
  main_required_checks         = lookup(each.value, "main_required_checks", [])
  main_bypass_app_ids          = lookup(each.value, "main_bypass_app_ids", [])
  production_environment       = lookup(each.value, "production_environment", true)
  production_admins_bypass     = lookup(each.value, "production_admins_bypass", true)
}

# Each repository here and its protect-main ruleset were adopted with import
# blocks (2026-11-03), and the production environments GitHub had created
# on first pipeline runs likewise (2026-12-10); both removed once applied.

# A cog's repository is held by its own module block (cogs.tf); these
# were declared here first.

moved {
  from = module.github_repo["evaluator-cog"]
  to   = module.evaluator.module.repository[0]
}

moved {
  from = module.github_repo["rotator-cog"]
  to   = module.rotator.module.repository[0]
}

# task-groomer-cog renamed task-refiner-cog: the repository moved to the
# refiner's block, and the new name renamed it in place.
moved {
  from = module.task_groomer.module.repository[0]
  to   = module.task_refiner.module.repository[0]
}

moved {
  from = module.github_repo["task-manager-cog"]
  to   = module.task_manager.module.repository[0]
}

moved {
  from = module.github_repo["transcription-cog"]
  to   = module.transcription.module.repository[0]
}

moved {
  from = module.github_repo["watcher-cog"]
  to   = module.watcher.module.repository[0]
}

moved {
  from = module.github_repo["wiki-curator-cog"]
  to   = module.wiki_curator.module.repository[0]
}

# deejay-cog's repository went back here when its function moved to
# music-history-cog (ecosystem-standards ADR-0020): kept, not replaced.
moved {
  from = module.deejay.module.repository[0]
  to   = module.github_repo["deejay-cog"]
}
