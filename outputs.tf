output "doppler_sync_role_arn" {
  description = "Paste into each Doppler config's AWS Parameter Store integration."
  value       = aws_iam_role.doppler_sync.arn
}

output "cogs" {
  description = "Per cog: the repository variables its deploy job reads, and where to look when a job dead-letters."
  value = {
    for name, m in {
      evaluator            = module.evaluator
      deejay               = module.deejay
      "deejaytools-worker" = module.deejaytools_worker
      transcription        = module.transcription
      "wiki-curator"       = module.wiki_curator
      "task-manager"       = module.task_manager
      "task-refiner"       = module.task_refiner
      rotator              = module.rotator
    } :
    name => {
      AWS_DEPLOY_ROLE_ARN = m.deploy_role_arn
      AWS_FUNCTION_NAME   = m.function_name
      AWS_REGION          = var.region
      queue_url           = m.queue_url
      dlq_url             = m.dlq_url
      alerts_topic_arn    = m.alerts_topic_arn
    }
  }
}

output "development_cogs" {
  description = "Per cog with a development function: the repository variables its development deploy reads, where to look when a job dead-letters, and its Doppler project, whose dev config syncs to Parameter Store (doppler/main.tf)."
  value = {
    for name, m in {
      evaluator            = module.evaluator_dev
      deejay               = module.deejay_dev
      "deejaytools-worker" = module.deejaytools_worker_dev
      transcription        = module.transcription_dev
      "wiki-curator"       = module.wiki_curator_dev
      "task-manager"       = module.task_manager_dev
      "task-refiner"       = module.task_refiner_dev
      rotator              = module.rotator_dev
      "deejay-fingerprint" = module.deejay_fingerprint_dev
      "deejay-library"     = module.deejay_library_dev
      "deejay-intake"      = module.deejay_intake_dev
      watcher              = module.watcher_dev
    } :
    name => {
      AWS_DEPLOY_ROLE_ARN_DEVELOPMENT = m.deploy_role_arn
      AWS_FUNCTION_NAME_DEVELOPMENT   = m.function_name
      doppler_project                 = m.doppler_project
      queue_url                       = m.queue_url
      dlq_url                         = m.dlq_url
      alerts_topic_arn                = m.alerts_topic_arn
    }
  }
}

output "deejay_fingerprint" {
  description = "music-catalog-cog's fingerprint function: the repository variables its deploy step reads, and where to look when a job dead-letters."
  value = {
    AWS_DEPLOY_ROLE_ARN = module.deejay_fingerprint.deploy_role_arn
    AWS_FUNCTION_NAME   = module.deejay_fingerprint.function_name
    queue_url           = module.deejay_fingerprint.queue_url
    dlq_url             = module.deejay_fingerprint.dlq_url
    alerts_topic_arn    = module.deejay_fingerprint.alerts_topic_arn
  }
}

output "deejay_library" {
  description = "music-catalog-cog's library function: the repository variables its deploy step reads, and where to look when a job dead-letters."
  value = {
    AWS_DEPLOY_ROLE_ARN = module.deejay_library.deploy_role_arn
    AWS_FUNCTION_NAME   = module.deejay_library.function_name
    queue_url           = module.deejay_library.queue_url
    dlq_url             = module.deejay_library.dlq_url
    alerts_topic_arn    = module.deejay_library.alerts_topic_arn
  }
}

output "deejay_intake" {
  description = "music-catalog-cog's new-music intake function: the repository variables its deploy step reads, and where to look when a job dead-letters."
  value = {
    AWS_DEPLOY_ROLE_ARN = module.deejay_intake.deploy_role_arn
    AWS_FUNCTION_NAME   = module.deejay_intake.function_name
    queue_url           = module.deejay_intake.queue_url
    dlq_url             = module.deejay_intake.dlq_url
    alerts_topic_arn    = module.deejay_intake.alerts_topic_arn
  }
}

output "watcher" {
  description = "watcher-cog's repository variables, and whether its schedule is on."
  value = {
    AWS_DEPLOY_ROLE_ARN = module.watcher.deploy_role_arn
    AWS_FUNCTION_NAME   = module.watcher.function_name
    AWS_REGION          = var.region
    alerts_topic_arn    = module.watcher.alerts_topic_arn
    schedule_state      = module.watcher.schedule_state
  }
}

output "doppler_consumers" {
  description = "Per worker's own Doppler project: each name its code reads → the vault's name for the value. doppler/ lays out each project's configs and syncs from this."
  # A cog's functions share its project, so their names merge:
  # music-catalog-cog's three functions read one.
  value = {
    for project, references in {
      for m in [
        module.evaluator,
        module.deejay,
        module.deejay_fingerprint,
        module.deejay_library,
        module.deejay_intake,
        module.deejaytools_worker,
        module.transcription,
        module.wiki_curator,
        module.task_manager,
        module.task_refiner,
        module.rotator,
        module.watcher,
      ] :
      m.doppler_project => m.doppler_references...
    } :
    project => merge(references...)
  }
}

locals {
  # api-kaianolevine-com's dispatch claim window, behind its run endpoints. The
  # watcher asks for every file on every tick, and the API dispatches a
  # file again once its claim is this old — on the reasoning that its job
  # has by then failed through every retry. That holds only while no job
  # can still be in flight after this long.
  #
  # A copy of CLAIM_WINDOW in the API's
  # src/kaianolevine_api/services/dispatch_claims.py, which owns it. CI's
  # scripts/check_claim_window.py fails the plan when the two differ.
  dispatch_claim_window_seconds = 6 * 3600

  # The cogs api-kaianolevine-com dispatches through those claims.
  # deejaytools-worker is not one: api-deejaytools holds its jobs' claims
  # and leases.
  cog_max_in_flight_seconds = {
    evaluator        = module.evaluator.max_in_flight_seconds
    deejay           = module.deejay.max_in_flight_seconds
    "deejay-library" = module.deejay_library.max_in_flight_seconds
    "deejay-intake"  = module.deejay_intake.max_in_flight_seconds
    transcription    = module.transcription.max_in_flight_seconds
    "wiki-curator"   = module.wiki_curator.max_in_flight_seconds
  }
}

output "dispatch_claim_headroom_seconds" {
  description = "Per cog: how far the API's dispatch claim window outlasts its longest possible job."
  value = {
    for name, seconds in local.cog_max_in_flight_seconds :
    name => local.dispatch_claim_window_seconds - seconds
  }

  precondition {
    condition = alltrue([
      for seconds in values(local.cog_max_in_flight_seconds) :
      seconds < local.dispatch_claim_window_seconds
    ])
    error_message = "A cog's queue can hold a job in flight longer than the API's six-hour dispatch claim window, so the watcher would dispatch a file that is still being retried. Shorten that cog's timeout or max_receive_count, or lengthen CLAIM_WINDOW in api-kaianolevine-com and dispatch_claim_window_seconds here together (scripts/check_claim_window.py fails CI while they differ)."
  }
}

output "producer_user_name" {
  description = "Mint its access key by hand, straight into Doppler."
  value       = aws_iam_user.producer.name
}

output "rotator_doppler_token_parameters" {
  description = "Put each Doppler service token here by hand, as a SecureString (see the README)."
  value       = local.rotator_doppler_token_parameters
}

output "rotator_doppler_oidc" {
  description = "What doppler/oidc.tf's rotator identity trusts: the account's STS issuer, the audience, and the rotator worker's role."
  value = {
    issuer   = aws_iam_outbound_web_identity_federation.this.issuer_identifier
    audience = local.rotator_doppler_oidc_audience
    role_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${module.rotator.worker_role_name}"
  }
}

output "rotator_railway_token_parameters" {
  description = "Where the rotator-cog Doppler config's sync puts each Railway project token (see the README)."
  value       = local.rotator_railway_token_parameters
}

output "pages_subdomains" {
  description = "Per Pages site: its pages.dev hostname. A branch's deploys are served at <branch>.<hostname>."
  value       = { for name, project in cloudflare_pages_project.site : name => project.subdomain }
}

output "cloudflare_account_id" {
  description = "The Cloudflare account the Pages projects live in, for the sites' pipeline deploys. Not a secret."
  value       = var.cloudflare_account_id
}

output "ci_roles" {
  description = "Repository variables for this repo's workflow: AWS_PLAN_ROLE_ARN and AWS_APPLY_ROLE_ARN."
  value = {
    AWS_PLAN_ROLE_ARN  = aws_iam_role.infra_plan.arn
    AWS_APPLY_ROLE_ARN = aws_iam_role.infra_apply.arn
  }
}

output "db_backups" {
  description = "The off-platform Postgres backup bucket, and the two users whose access keys are minted by hand straight into Doppler."
  value = {
    bucket      = aws_s3_bucket.db_backups.bucket
    writer_user = aws_iam_user.db_backup_writer.name
    reader_user = aws_iam_user.db_backup_reader.name
  }
}

output "pipeline_ruleset" {
  description = "What the rulesets root's pipeline-main ruleset reads from this one: the repositories declared without protect-main, never held, and the Apps that bypass it: the promote App for releases, the apply's App for a new repository's first commit."
  value = {
    excluded_repositories = [
      for name, repo in local.github_repos : name
      if !lookup(repo, "protect_main", true)
    ]
    bypass_app_ids = [local.promote_app_id, local.infra_write_app_id]
  }
}
