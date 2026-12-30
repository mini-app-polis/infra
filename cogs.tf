# One module per pipeline cog. Adding a cog is adding a block here: the
# block creates its repository, doppler/github.tf gives the repository its
# deploy variables (AWS_DEPLOY_ROLE_ARN, AWS_FUNCTION_NAME, AWS_REGION) when
# doppler/ is next applied, and the apply job files a board task to confirm
# the new alert email subscription (scripts/file_sns_confirmations.py).
#
# handler, architecture and the runtime must match the cog's deploy job in
# its ci.yml. Secrets are listed by name only; their values are in Doppler.

locals {
  # Vault names whose value is not a setting: the secrets doppler/ references
  # in mini-app-polis-secrets, and Spotify's and TIDAL's, in their own
  # projects. Read from
  # the files doppler/ sorts its references by, so every worker's
  # SETTINGS_ALLOWLIST names exactly what its Doppler config references in
  # mini-app-polis-settings.
  non_settings_names = toset(concat(
    jsondecode(file("${path.module}/doppler/vault_secret_names.tf.json")).locals.vault_secret_names,
    jsondecode(file("${path.module}/doppler/spotify_names.tf.json")).locals.spotify_names,
    jsondecode(file("${path.module}/doppler/tidal_names.tf.json")).locals.tidal_names,
  ))
}

module "evaluator" {
  source = "./modules/cog-worker"

  # Its workflows ask for write where they need it.
  repository_settings = { default_workflow_permissions = "read" }

  name                     = "evaluator"
  github_repo              = "mini-app-polis/evaluator-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  handler         = "evaluator_cog.adapters.lambda_worker.lambda_handler"
  architecture    = "arm64"
  timeout_seconds = 300
  memory_mb       = 1024

  # A fleet pass is one job per repo, so 20 runs most of the fleet in one
  # wave. Each job posts back to one Railway container (single uvicorn
  # process, default 15-connection pool), but the posts are short. The
  # tighter limit in LLM mode is Anthropic's tokens per minute: 429s are
  # retried, but a retry still has to fit inside the 300s timeout.
  max_concurrency = 20

  # Reads its own Doppler project, evaluator-cog (README.md, "Doppler
  # layout"); the names below say which vault value each one references.
  # GITHUB_TOKEN is the name the code reads; its value is the fleet's one
  # read-only GitHub token, GITHUB_DASHBOARD_TOKEN.
  ssm_parameters = {
    EVALUATOR_COG_API_KEY = "EVALUATOR_COG_API_KEY"
    GITHUB_TOKEN          = "GITHUB_DASHBOARD_TOKEN"
  }
  ssm_optional_parameters = {
    ANTHROPIC_API_KEY = "ANTHROPIC_API_KEY"
    ANTHROPIC_MODEL   = "ANTHROPIC_MODEL"
    LOGGING_LEVEL     = "LOGGING_LEVEL"
    SENTRY_DSN_COGS   = "SENTRY_DSN_COGS"
  }
}

# The same evaluator for development, deployed from evaluator-cog's dev
# branch, reading its Doppler dev config and calling back to the development
# API. It exists for the pipeline's release check (README, "Development
# environment for a cog"), which sends it one deterministic evaluation. It
# has no Anthropic settings, so development never makes a paid model call.
# Idle, it costs nothing.
module "evaluator_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.evaluator.repository_id

  name                     = "evaluator-dev"
  deployment               = "development"
  github_repo              = "mini-app-polis/evaluator-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler         = "evaluator_cog.adapters.lambda_worker.lambda_handler"
  architecture    = "arm64"
  timeout_seconds = 300
  memory_mb       = 1024

  # One release check at a time.
  max_concurrency = 2

  ssm_parameters = {
    EVALUATOR_COG_API_KEY = "EVALUATOR_COG_API_KEY"
    GITHUB_TOKEN          = "GITHUB_DASHBOARD_TOKEN"
  }
  ssm_optional_parameters = {
    LOGGING_LEVEL   = "LOGGING_LEVEL"
    SENTRY_DSN_COGS = "SENTRY_DSN_COGS"
  }
}

# music-history-cog's function, deejay-cog's until the split
# (ecosystem-standards ADR-0020). It kept deejay-cog's function name, so its
# queue, alarms and the API's queue name did not change when it moved.
module "deejay" {
  source = "./modules/cog-worker"

  # music-history-cog's repository is held by github_repos.tf, as
  # music-catalog-cog's is; this block names it. deejay-cog's, which this
  # block held, is back in github_repos.tf until it is archived.
  create_repository    = false
  github_repository_id = module.github_repo["music-history-cog"].repo_id

  name                     = "deejay"
  github_repo              = "mini-app-polis/music-history-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  # The handler module is music-history-cog's to build. x86_64: cryptography,
  # cffi and rpds-py ship compiled wheels the deploy builds for
  # x86_64-manylinux_2_17.
  handler      = "music_history_cog.worker.lambda_handler"
  architecture = "x86_64"

  # The library jobs fill the run: the nightly library run (scan, trash,
  # identify, backfill, sync, duplicate report) and the library reconcile,
  # scheduled on its own, each work until the worker's deadline when they
  # have a backlog, and carry on in the next run. A failing job holds
  # the FIFO queue for up to max_receive_count x (timeout + 60s), about 33
  # minutes here, so this stays below Lambda's 900s ceiling. 2048 MB: a
  # new-music run of 25 files ran out of memory at 1024 MB, in a container
  # that had already run the library jobs.
  timeout_seconds = 600
  memory_mb       = 2048

  # The library jobs fill the run: the worker stops each one a margin
  # before the timeout, so any run with a full backlog lands past the
  # default 80%. The alarm sits past that stop instead, firing only on a job
  # that overran its own deadline.
  duration_alarm_ratio = 0.97

  # Half an hour past the threshold, so about an hour's wait in all: jobs
  # share this serialised queue, and a healthy backlog alone reaches the
  # threshold.
  stalled_alarm_periods = 6

  # Serialised: two sweeps of one Drive folder race to upload and archive
  # the same files. FIFO with one message group, so jobs queue without
  # being throttled; 3 receives is then three real failures.
  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  environment = {
    SPOTIPY_REDIRECT_URI  = "http://127.0.0.1:8888/callback"
    VDJ_HISTORY_FOLDER_ID = "1HGxEr5ocY9JLtXcJqDRIOD95rXU6QLUW"
  }

  # Reads music-history-cog's Doppler project, named for its repository
  # (README.md, "Doppler layout"), under deejay-cog's names but for the API
  # key; the names below say which vault value each one references.
  ssm_parameters = {
    GOOGLE_CREDENTIALS_JSON   = "GOOGLE_CREDENTIALS_JSON"
    MUSIC_HISTORY_COG_API_KEY = "MUSIC_HISTORY_COG_API_KEY"
  }
  # Files with no usable tags go on to the fingerprint function
  # (deejay-cog ADR-0007, decision 3).
  send_queues = {
    DEEJAY_FINGERPRINT_QUEUE_URL = {
      url = module.deejay_fingerprint.queue_url
      arn = module.deejay_fingerprint.queue_arn
    }
  }

  # The new-music intake's and the library's folders (FX Music's too), the identify,
  # backfill, reconcile and sync chunks, the backfill's skip list, the
  # scan's listing budget, where every music flow keeps its run records
  # (deejay-cog ADR-0007, ADR-0008), and how far back the set playlists'
  # and SwingStation's backfills reach. The steps' modes are the API's feature
  # flags, not settings (deejay-cog ADR-0008).
  ssm_optional_parameters = {
    FX_LIBRARY_ROOT_FOLDER_ID       = "FX_LIBRARY_ROOT_FOLDER_ID"
    GOOGLE_CALENDAR_ID              = "GOOGLE_CALENDAR_ID"
    LIBRARY_BACKFILL_CHUNK_SIZE     = "LIBRARY_BACKFILL_CHUNK_SIZE"
    LIBRARY_BACKFILL_SKIP_FILE_IDS  = "LIBRARY_BACKFILL_SKIP_FILE_IDS"
    LIBRARY_IDENTIFY_CHUNK_SIZE     = "LIBRARY_IDENTIFY_CHUNK_SIZE"
    LIBRARY_RECONCILE_CHUNK_SIZE    = "LIBRARY_RECONCILE_CHUNK_SIZE"
    LIBRARY_ROOT_FOLDER_ID          = "LIBRARY_ROOT_FOLDER_ID"
    LIBRARY_SCAN_LISTING_SECONDS    = "LIBRARY_SCAN_LISTING_SECONDS"
    LIBRARY_SYNC_CHUNK_SIZE         = "LIBRARY_SYNC_CHUNK_SIZE"
    LOGGING_LEVEL                   = "LOGGING_LEVEL"
    MUSIC_TAGGING_STATE_FOLDER_ID   = "MUSIC_TAGGING_STATE_FOLDER_ID"
    NEW_MUSIC_DESTINATION_FOLDER_ID = "NEW_MUSIC_DESTINATION_FOLDER_ID"
    NEW_MUSIC_INPUT_FOLDER_ID       = "NEW_MUSIC_INPUT_FOLDER_ID"
    NEW_MUSIC_MAX_FILES_PER_RUN     = "NEW_MUSIC_MAX_FILES_PER_RUN"
    NEW_MUSIC_ORIGINALS_FOLDER_ID   = "NEW_MUSIC_ORIGINALS_FOLDER_ID"
    NEW_MUSIC_REVIEW_FOLDER_ID      = "NEW_MUSIC_REVIEW_FOLDER_ID"
    SENTRY_DSN_COGS                 = "SENTRY_DSN_COGS"
    SPOTIFY_BACKFILL_FROM           = "SPOTIFY_BACKFILL_FROM"
    SPOTIFY_RADIO_PLAYLIST_ID       = "SPOTIFY_RADIO_PLAYLIST_ID"
    SPOTIPY_CLIENT_ID               = "SPOTIPY_CLIENT_ID"
    SPOTIPY_CLIENT_SECRET           = "SPOTIPY_CLIENT_SECRET"
    SPOTIPY_REFRESH_TOKEN           = "SPOTIPY_REFRESH_TOKEN"
    SWINGSTATION_API_KEY            = "SWINGSTATION_API_KEY"
    SWINGSTATION_BACKFILL_FROM      = "SWINGSTATION_BACKFILL_FROM"
    TIDAL_BACKFILL_FROM             = "TIDAL_BACKFILL_FROM"
    TIDAL_CLIENT_ID                 = "TIDAL_CLIENT_ID"
    TIDAL_CLIENT_SECRET             = "TIDAL_CLIENT_SECRET"
    TIDAL_RADIO_PLAYLIST_ID         = "TIDAL_RADIO_PLAYLIST_ID"
    TIDAL_REFRESH_TOKEN             = "TIDAL_REFRESH_TOKEN"
  }
}

# music-catalog-cog's fingerprint function, deejay-cog's until the split
# (ecosystem-standards ADR-0020): identifies a music file with no usable tags
# by its fingerprint (deejay-cog ADR-0007, decisions 3 and 4). It runs from
# music-catalog-cog's package, deployed through its own role, with
# chromaprint's fpcalc from the layer. Kept apart from the deejay worker so only this
# function carries the binary, and so the AcoustID rate limit (3 requests a
# second) and its longer per-file time hold up nothing else.
module "deejay_fingerprint" {
  source = "./modules/cog-worker"

  # music-catalog-cog's repository is held by github_repos.tf, as
  # deejaytools-worker-cog's is; this block names it.
  create_repository    = false
  github_repository_id = module.github_repo["music-catalog-cog"].repo_id

  name                     = "deejay-fingerprint"
  github_repo              = "mini-app-polis/music-catalog-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  # The handler module is music-catalog-cog's to build. x86_64, like the
  # deejay worker, and the only architecture chromaprint ships fpcalc for.
  handler      = "music_catalog_cog.fingerprint.lambda_handler"
  architecture = "x86_64"
  layers       = [aws_lambda_layer_version.fpcalc.arn]

  timeout_seconds = 300
  memory_mb       = 1024

  # Identify fingerprints as many files as the run allows and stops a
  # margin before the timeout; the alarm sits past that stop, as the
  # deejay worker's does.
  duration_alarm_ratio = 0.97

  # One at a time, for AcoustID's rate limit. FIFO with one message group,
  # as the deejay worker is, so files queue without being throttled.
  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  # The Spotify client of its second opinion refuses to start without a
  # redirect URI, though a refresh-token client never redirects; the deejay
  # worker's value.
  environment = {
    SPOTIPY_REDIRECT_URI = "http://127.0.0.1:8888/callback"
  }

  # Reads music-catalog-cog's Doppler project, named for its repository,
  # under deejay-cog's names but for the API key.
  ssm_parameters = {
    ACOUSTID_API_KEY          = "ACOUSTID_API_KEY"
    GOOGLE_CREDENTIALS_JSON   = "GOOGLE_CREDENTIALS_JSON"
    MUSIC_CATALOG_COG_API_KEY = "MUSIC_CATALOG_COG_API_KEY"
  }
  # It finishes the new-music intake for the files it identifies, so it
  # reads the same folders as the deejay worker (its modes are the API's
  # feature flags). Spotify's search is its second opinion when a library
  # file's fingerprint and tags disagree (deejay-cog ADR-0008), with the
  # deejay worker's Spotify credentials.
  ssm_optional_parameters = {
    LOGGING_LEVEL                   = "LOGGING_LEVEL"
    MUSIC_TAGGING_STATE_FOLDER_ID   = "MUSIC_TAGGING_STATE_FOLDER_ID"
    NEW_MUSIC_DESTINATION_FOLDER_ID = "NEW_MUSIC_DESTINATION_FOLDER_ID"
    NEW_MUSIC_INPUT_FOLDER_ID       = "NEW_MUSIC_INPUT_FOLDER_ID"
    NEW_MUSIC_ORIGINALS_FOLDER_ID   = "NEW_MUSIC_ORIGINALS_FOLDER_ID"
    NEW_MUSIC_REVIEW_FOLDER_ID      = "NEW_MUSIC_REVIEW_FOLDER_ID"
    RETAG_MIN_CONFIDENCE            = "RETAG_MIN_CONFIDENCE"
    SENTRY_DSN_COGS                 = "SENTRY_DSN_COGS"
    SPOTIPY_CLIENT_ID               = "SPOTIPY_CLIENT_ID"
    SPOTIPY_CLIENT_SECRET           = "SPOTIPY_CLIENT_SECRET"
    SPOTIPY_REFRESH_TOKEN           = "SPOTIPY_REFRESH_TOKEN"
  }
}

# music-catalog-cog's library function, deejay-cog's until the split
# (ecosystem-standards ADR-0020): the library modes (every library-* mode), on
# a queue of their own. A library run works until its deadline when it has
# a backlog, and on the deejay worker's FIFO queue a run that kept failing
# held every job behind it, live-play ingest included, for half an hour.
# Here a library run waits only on another library run. It runs from
# music-catalog-cog's package, deployed through its own role; its handler
# accepts library-* modes alone, so any other mode fails and is dead-lettered
# rather than run. The API derives this queue's name from the cog name
# deejay-library, as for every cog (job_queue.queue_name).
module "deejay_library" {
  source = "./modules/cog-worker"

  # music-catalog-cog's repository is held by github_repos.tf, as
  # deejaytools-worker-cog's is; this block names it.
  create_repository    = false
  github_repository_id = module.github_repo["music-catalog-cog"].repo_id

  name                     = "deejay-library"
  github_repo              = "mini-app-polis/music-catalog-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  # The handler module is music-catalog-cog's to build. x86_64, like the
  # deejay worker, for the same compiled wheels.
  handler      = "music_catalog_cog.library_worker.lambda_handler"
  architecture = "x86_64"

  # Lambda's ceiling: a library step with a backlog works until the
  # worker's deadline and carries on in the next run, so a longer run is
  # fewer runs. A failing job holds this queue for up to
  # max_receive_count x (timeout + 60s), 48 minutes, and holds nothing
  # else. 2048 MB, as the deejay worker.
  timeout_seconds = 900
  memory_mb       = 2048

  # Every run with a full backlog stops a margin before the timeout, so
  # the alarm sits past that stop, as the deejay worker's does.
  duration_alarm_ratio = 0.97

  # Serialised, as the deejay worker: two library runs over one Drive
  # library race each other. FIFO with one message group, so runs queue
  # without being throttled; 3 receives is then three real failures.
  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  environment = {
    SPOTIPY_REDIRECT_URI = "http://127.0.0.1:8888/callback"
  }

  # Reads music-catalog-cog's Doppler project, named for its repository,
  # under deejay-cog's names but for the API key: the library steps share
  # the music flows' folders, run records and Spotify client.
  ssm_parameters = {
    GOOGLE_CREDENTIALS_JSON   = "GOOGLE_CREDENTIALS_JSON"
    MUSIC_CATALOG_COG_API_KEY = "MUSIC_CATALOG_COG_API_KEY"
  }
  # Identify hands files with no usable tags to the fingerprint function.
  send_queues = {
    DEEJAY_FINGERPRINT_QUEUE_URL = {
      url = module.deejay_fingerprint.queue_url
      arn = module.deejay_fingerprint.queue_arn
    }
  }
  ssm_optional_parameters = {
    FX_LIBRARY_ROOT_FOLDER_ID       = "FX_LIBRARY_ROOT_FOLDER_ID"
    LIBRARY_BACKFILL_CHUNK_SIZE     = "LIBRARY_BACKFILL_CHUNK_SIZE"
    LIBRARY_BACKFILL_SKIP_FILE_IDS  = "LIBRARY_BACKFILL_SKIP_FILE_IDS"
    LIBRARY_IDENTIFY_CHUNK_SIZE     = "LIBRARY_IDENTIFY_CHUNK_SIZE"
    LIBRARY_RECONCILE_CHUNK_SIZE    = "LIBRARY_RECONCILE_CHUNK_SIZE"
    LIBRARY_ROOT_FOLDER_ID          = "LIBRARY_ROOT_FOLDER_ID"
    LIBRARY_SCAN_LISTING_SECONDS    = "LIBRARY_SCAN_LISTING_SECONDS"
    LIBRARY_SYNC_CHUNK_SIZE         = "LIBRARY_SYNC_CHUNK_SIZE"
    LOGGING_LEVEL                   = "LOGGING_LEVEL"
    MUSIC_TAGGING_STATE_FOLDER_ID   = "MUSIC_TAGGING_STATE_FOLDER_ID"
    NEW_MUSIC_DESTINATION_FOLDER_ID = "NEW_MUSIC_DESTINATION_FOLDER_ID"
    NEW_MUSIC_INPUT_FOLDER_ID       = "NEW_MUSIC_INPUT_FOLDER_ID"
    NEW_MUSIC_MAX_FILES_PER_RUN     = "NEW_MUSIC_MAX_FILES_PER_RUN"
    NEW_MUSIC_ORIGINALS_FOLDER_ID   = "NEW_MUSIC_ORIGINALS_FOLDER_ID"
    NEW_MUSIC_REVIEW_FOLDER_ID      = "NEW_MUSIC_REVIEW_FOLDER_ID"
    SENTRY_DSN_COGS                 = "SENTRY_DSN_COGS"
    SPOTIFY_RADIO_PLAYLIST_ID       = "SPOTIFY_RADIO_PLAYLIST_ID"
    SPOTIPY_CLIENT_ID               = "SPOTIPY_CLIENT_ID"
    SPOTIPY_CLIENT_SECRET           = "SPOTIPY_CLIENT_SECRET"
    SPOTIPY_REFRESH_TOKEN           = "SPOTIPY_REFRESH_TOKEN"
  }
}

# music-catalog-cog's new-music intake function, deejay-cog's until the split
# (ecosystem-standards ADR-0020), on a queue of its own. A
# batch of several hundred files drains 25 files a run, each run queueing
# the next, and on the deejay worker's FIFO queue that held process-new-files
# and ingest-live-history for about two hours on 2026-11-13 (and tripped
# deejay-queue-stalled). Here an intake run waits only on another intake run,
# and this queue's stalled alarm is sized by an intake run, not by whatever
# else shares the queue. Still one run at a time: intake moves files. Its
# handler accepts new-music alone, so any other mode fails and is
# dead-lettered rather than run. The API derives this queue's name from the
# cog name deejay-intake (job_queue.queue_name).
module "deejay_intake" {
  source = "./modules/cog-worker"

  # music-catalog-cog's repository is held by github_repos.tf, as
  # deejaytools-worker-cog's is; this block names it.
  create_repository    = false
  github_repository_id = module.github_repo["music-catalog-cog"].repo_id

  name                     = "deejay-intake"
  github_repo              = "mini-app-polis/music-catalog-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  # The handler module is music-catalog-cog's to build. x86_64, like the
  # deejay worker, for the same compiled wheels.
  handler      = "music_catalog_cog.intake_worker.lambda_handler"
  architecture = "x86_64"

  # As the deejay worker, where intake ran until now: a run takes at most
  # NEW_MUSIC_MAX_FILES_PER_RUN files and stops a margin before its deadline.
  # 2048 MB: a new-music run of 25 files ran out of memory at 1024 MB.
  timeout_seconds = 600
  memory_mb       = 2048

  # A run with a full batch stops a margin before the timeout, so the alarm
  # sits past that stop, as the deejay worker's does.
  duration_alarm_ratio = 0.97

  # Serialised: two intake runs over one input folder race to move the same
  # files. FIFO with one message group, so runs queue without being
  # throttled; 3 receives is then three real failures.
  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  environment = {
    SPOTIPY_REDIRECT_URI = "http://127.0.0.1:8888/callback"
  }

  # Reads music-catalog-cog's Doppler project, named for its repository,
  # under deejay-cog's names but for the API key.
  ssm_parameters = {
    GOOGLE_CREDENTIALS_JSON   = "GOOGLE_CREDENTIALS_JSON"
    MUSIC_CATALOG_COG_API_KEY = "MUSIC_CATALOG_COG_API_KEY"
  }
  # Files with no usable tags go on to the fingerprint function
  # (deejay-cog ADR-0007, decision 3).
  send_queues = {
    DEEJAY_FINGERPRINT_QUEUE_URL = {
      url = module.deejay_fingerprint.queue_url
      arn = module.deejay_fingerprint.queue_arn
    }
  }
  ssm_optional_parameters = {
    FX_LIBRARY_ROOT_FOLDER_ID       = "FX_LIBRARY_ROOT_FOLDER_ID"
    LIBRARY_BACKFILL_CHUNK_SIZE     = "LIBRARY_BACKFILL_CHUNK_SIZE"
    LIBRARY_BACKFILL_SKIP_FILE_IDS  = "LIBRARY_BACKFILL_SKIP_FILE_IDS"
    LIBRARY_IDENTIFY_CHUNK_SIZE     = "LIBRARY_IDENTIFY_CHUNK_SIZE"
    LIBRARY_RECONCILE_CHUNK_SIZE    = "LIBRARY_RECONCILE_CHUNK_SIZE"
    LIBRARY_ROOT_FOLDER_ID          = "LIBRARY_ROOT_FOLDER_ID"
    LIBRARY_SCAN_LISTING_SECONDS    = "LIBRARY_SCAN_LISTING_SECONDS"
    LIBRARY_SYNC_CHUNK_SIZE         = "LIBRARY_SYNC_CHUNK_SIZE"
    LOGGING_LEVEL                   = "LOGGING_LEVEL"
    MUSIC_TAGGING_STATE_FOLDER_ID   = "MUSIC_TAGGING_STATE_FOLDER_ID"
    NEW_MUSIC_DESTINATION_FOLDER_ID = "NEW_MUSIC_DESTINATION_FOLDER_ID"
    NEW_MUSIC_INPUT_FOLDER_ID       = "NEW_MUSIC_INPUT_FOLDER_ID"
    NEW_MUSIC_MAX_FILES_PER_RUN     = "NEW_MUSIC_MAX_FILES_PER_RUN"
    NEW_MUSIC_ORIGINALS_FOLDER_ID   = "NEW_MUSIC_ORIGINALS_FOLDER_ID"
    NEW_MUSIC_REVIEW_FOLDER_ID      = "NEW_MUSIC_REVIEW_FOLDER_ID"
    SENTRY_DSN_COGS                 = "SENTRY_DSN_COGS"
    SPOTIFY_RADIO_PLAYLIST_ID       = "SPOTIFY_RADIO_PLAYLIST_ID"
    SPOTIPY_CLIENT_ID               = "SPOTIPY_CLIENT_ID"
    SPOTIPY_CLIENT_SECRET           = "SPOTIPY_CLIENT_SECRET"
    SPOTIPY_REFRESH_TOKEN           = "SPOTIPY_REFRESH_TOKEN"
  }
}

# api-deejaytools' heavy jobs (ecosystem-standards ADR-0020, section 4):
# song builds, Drive jobs, song lengths, FFmpeg audio checks, waveforms and
# the deleted-event folder sweep. api-deejaytools enqueues a job when it
# creates one, with a key of its own that may send to this queue alone
# (local.api_producers, account.tf). The worker claims the job through
# api-deejaytools' internal routes as a named machine, does the Drive and
# FFmpeg work, and posts the result back; claims, leases and retries stay in
# the API. The queue is deejaytools-worker-jobs.fifo.
module "deejaytools_worker" {
  source = "./modules/cog-worker"

  # The repository is held by github_repos.tf, where it was declared before
  # any function deployed from it, and stays there: this block names it, as
  # music-catalog-cog's functions name music-catalog-cog's.
  create_repository    = false
  github_repository_id = module.github_repo["deejaytools-worker-cog"].repo_id

  name                     = "deejaytools-worker"
  github_repo              = "mini-app-polis/deejaytools-worker-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.deejaytools_api_base_url
  non_settings_names       = local.non_settings_names

  # x86_64, like the deejay functions: the FFmpeg layer is the static linux
  # x86_64 build, and the deploy builds the same manylinux wheels as theirs.
  handler      = "deejaytools_worker_cog.worker.lambda_handler"
  architecture = "x86_64"
  layers       = [aws_lambda_layer_version.ffmpeg.arn]

  # Sized by a song build, the largest job: up to 110 MB of upload bytes
  # fetched from the API, held in memory and written to /tmp, run through
  # FFmpeg, then uploaded to Drive. 3008 MB for the bytes and their copies
  # with room to spare, and for the two vCPUs Lambda gives at that size,
  # which FFmpeg uses. Lambda's ceiling for the timeout: two transfers of
  # 110 MB and a transcode are minutes on a slow Drive. A failing job holds
  # this queue for up to max_receive_count x (timeout + 60s), 48 minutes,
  # and holds nothing else.
  timeout_seconds = 900
  memory_mb       = 3008

  # Serialised to start: a song build and a folder sweep over one event's
  # Drive folder would race. FIFO with one message group, as deejay, so jobs
  # queue without being throttled; 3 receives is then three real failures.
  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  # Reads its own Doppler project, deejaytools-worker-cog (README.md,
  # "Doppler layout"); the names below say which vault value each one
  # references.
  # GOOGLE_DRIVE_PARENT_FOLDER_ID is the deejaytools Drive root, the vault
  # value api-deejaytools reads: the folder sweep lists its event folders, and
  # a production trash moves a file under its _deprecated folder.
  ssm_parameters          = local.deejaytools_worker_ssm_parameters
  ssm_optional_parameters = local.deejaytools_worker_ssm_optional_parameters
}

locals {
  deejaytools_worker_ssm_parameters = {
    DEEJAYTOOLS_WORKER_COG_API_KEY = "DEEJAYTOOLS_WORKER_COG_API_KEY"
    GOOGLE_CREDENTIALS_JSON        = "GOOGLE_CREDENTIALS_JSON"
    GOOGLE_DRIVE_PARENT_FOLDER_ID  = "GOOGLE_DRIVE_PARENT_FOLDER_ID"
  }
  deejaytools_worker_ssm_optional_parameters = {
    LOGGING_LEVEL   = "LOGGING_LEVEL"
    SENTRY_DSN_COGS = "SENTRY_DSN_COGS"
  }
}

# The same worker for development: api-dev's song builds and Drive jobs,
# so dev uploads are built and the live contract and e2e suites run end to
# end. Deployed from deejaytools-worker-cog's dev branch; reads that
# repository's Doppler dev config (dev's Drive root and dev's key for
# api-dev), and calls back to api-dev. api-deejaytools in development
# sends to its queue, deejaytools-worker-dev-jobs.fifo, with its own
# development key (local.api_producers, account.tf). Sized and
# serialised as production's, so the two behave alike; idle, it costs
# nothing.
module "deejaytools_worker_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.github_repo["deejaytools-worker-cog"].repo_id

  name                     = "deejaytools-worker-dev"
  deployment               = "development"
  github_repo              = "mini-app-polis/deejaytools-worker-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.deejaytools_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "deejaytools_worker_cog.worker.lambda_handler"
  architecture = "x86_64"
  layers       = [aws_lambda_layer_version.ffmpeg.arn]

  timeout_seconds = 900
  memory_mb       = 3008

  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  ssm_parameters          = local.deejaytools_worker_ssm_parameters
  ssm_optional_parameters = local.deejaytools_worker_ssm_optional_parameters
}

module "transcription" {
  source = "./modules/cog-worker"

  name                     = "transcription"
  github_repo              = "mini-app-polis/transcription-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  handler      = "transcription_cog.worker.lambda_handler"
  architecture = "arm64"

  # Where SES stores the emailed Plaud transcripts this function is also
  # invoked for (plaud_email.tf).
  environment = {
    PLAUD_INTAKE_BUCKET = local.plaud_intake_bucket
  }

  # The slowest run in four weeks was about 2.4 min, but the timeout is set
  # by the worst case, not the typical run: transcription-cog budgets
  # 720 s of Whisper and Claude timeouts plus Drive and the task request for
  # one voice note. Below 900 s a slow but healthy note is killed mid-run and retried.
  timeout_seconds = 900
  memory_mb       = 512

  # One file per job, serialised. FIFO with one message group, as deejay.
  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  # Reads its own Doppler project, transcription-cog (README.md, "Doppler
  # layout"); the names below say which vault value each one references.
  ssm_parameters = {
    ANTHROPIC_API_KEY                  = "ANTHROPIC_API_KEY"
    GOOGLE_CREDENTIALS_JSON            = "GOOGLE_CREDENTIALS_JSON"
    GOOGLE_DRIVE_VOICE_INBOX_FOLDER_ID = "GOOGLE_DRIVE_VOICE_INBOX_FOLDER_ID"
    NOTES_INPUT_FOLDER_ID              = "NOTES_INPUT_FOLDER_ID"
    NOTES_PROCESSED_FOLDER_ID          = "NOTES_PROCESSED_FOLDER_ID"
    OPENAI_API_KEY                     = "OPENAI_API_KEY"
    TRANSCRIPTION_COG_API_KEY          = "TRANSCRIPTION_COG_API_KEY"
  }
  # Tuning the code has defaults for: set in Doppler to override.
  # NOTES_NOT_LESSONS_FOLDER_ID is where a file whose name is not a lesson's
  # is set aside; unset, it stays in the input folder, as before.
  # PLAUD_INTAKE_SENDERS names who may email transcripts in (plaud_email.tf);
  # unset, Plaud's own address only.
  ssm_optional_parameters = {
    ARCHIVE_RETENTION_DAYS      = "ARCHIVE_RETENTION_DAYS"
    CLAUDE_MODEL                = "CLAUDE_MODEL"
    LLM_MODEL                   = "LLM_MODEL"
    LLM_PROVIDER                = "LLM_PROVIDER"
    LOGGING_LEVEL               = "LOGGING_LEVEL"
    MIN_TRANSCRIPT_CHARS        = "MIN_TRANSCRIPT_CHARS"
    NOTES_NOT_LESSONS_FOLDER_ID = "NOTES_NOT_LESSONS_FOLDER_ID"
    PLAUD_INTAKE_SENDERS        = "PLAUD_INTAKE_SENDERS"
    SENTRY_DSN_COGS             = "SENTRY_DSN_COGS"
    WHISPER_MODEL               = "WHISPER_MODEL"
  }
}

# The wiki curator's worker (wiki-curator-cog ADR-0006). One job per
# message: link one source, consolidate named entities, or generate named
# entities' prose. The API enqueues a link when a source is composed (behind
# flags.wcs.wiki_jobs_enabled, off until switched on) and the follow-ons each
# job names; the worker reads and writes the wiki state through the API.
module "wiki_curator" {
  source = "./modules/cog-worker"

  name                     = "wiki-curator"
  github_repo              = "mini-app-polis/wiki-curator-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  handler      = "wiki_curator_cog.worker.lambda_handler"
  architecture = "arm64"

  # A generate job is up to 25 entities, one model call each, one after
  # another; a link job is one source's statements in a call or two. The
  # worst case is the 25-entity job against a slow model, so 900 s, and the
  # worker stops itself 30 s short of it and returns the record.
  timeout_seconds = 900
  # The export and the three state documents are read whole, about 30 MB of
  # JSON in memory with the parsed copies.
  memory_mb = 1024

  # FIFO, and the API picks each job's message group by what it writes
  # (api-kaianolevine-com wiki_dispatch.group_for): consolidate and generate
  # share one group, so two never pay for one entity; link runs a group per
  # source and materialise spreads over a few page groups. This is the
  # ceiling on how many run at once across all groups. Every job starts by
  # reading the whole export from the API, and five of those at once got
  # 502s from it (2026-10-18), so it stays low: 2 is AWS's floor for a
  # mapping's maximum.
  fifo              = true
  max_concurrency   = 2
  max_receive_count = 3

  # Reads its own Doppler project, wiki-curator-cog (README.md, "Doppler
  # layout"); the names below say which vault value each one references.
  ssm_parameters = {
    ANTHROPIC_API_KEY        = "ANTHROPIC_API_KEY"
    WIKI_CURATOR_COG_API_KEY = "WIKI_CURATOR_COG_API_KEY"
  }
  ssm_optional_parameters = {
    LLM_MODEL       = "LLM_MODEL"
    LLM_PROVIDER    = "LLM_PROVIDER"
    LOGGING_LEVEL   = "LOGGING_LEVEL"
    SENTRY_DSN_COGS = "SENTRY_DSN_COGS"
  }
}

# The one writer to the task board. A source asks the API for a task
# (POST /v1/tasks) and the API enqueues it here; the worker composes the
# task, mints its id and creates it in Asana. It reads and writes nothing
# through the API but its run reports.
module "task_manager" {
  source = "./modules/cog-worker"

  name                     = "task-manager"
  github_repo              = "mini-app-polis/task-manager-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  handler      = "task_manager_cog.worker.lambda_handler"
  architecture = "arm64"

  # The longest job is the sweep: the whole board read and checked, its
  # records written, then agent dispatch, which makes several GitHub requests
  # for each Ready task's repository. 300 s leaves room for slow requests;
  # the worker stops itself 20 s short of it, and dispatch starts no task
  # with less than 30 s left.
  timeout_seconds = 300
  memory_mb       = 256

  # Serialised: ids are minted as the highest on the board plus one, which
  # is only safe one job at a time. FIFO with one message group, as deejay.
  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  # The refining sweep, every half hour: every task waiting to be worked,
  # checked against the definition of ready. On the queue, so it never runs
  # beside a job creating a task. At :15 and :45, so REFINE_TIMES and
  # AGENT_TIMES can name either half of an hour.
  schedules = {
    sweep = {
      expression = "cron(15,45 * * * ? *)"
      body       = jsonencode({ type = "task.sweep", version = 1 })
    }
  }

  # Reads its own Doppler project, task-manager-cog (README.md, "Doppler
  # layout"); the names below say which vault value each one references.
  ssm_parameters = {
    ASANA_ACCESS_TOKEN       = "ASANA_ACCESS_TOKEN"
    ASANA_INBOX_PROJECT_ID   = "ASANA_INBOX_PROJECT_ID"
    ASANA_WORKSPACE_ID       = "ASANA_WORKSPACE_ID"
    TASK_MANAGER_COG_API_KEY = "TASK_MANAGER_COG_API_KEY"
  }
  ssm_optional_parameters = {
    ASANA_INBOX_SECTION_ID = "ASANA_INBOX_SECTION_ID"
    REFINE_AUTO_READY      = "REFINE_AUTO_READY"
    REFINE_DISPATCH        = "REFINE_DISPATCH"
    REFINE_DISPATCH_LIMIT  = "REFINE_DISPATCH_LIMIT"
    REFINE_TIMES           = "REFINE_TIMES"
    SWEEP_TIMEZONE         = "SWEEP_TIMEZONE"
    REFINE_SECTIONS        = "REFINE_SECTIONS"
    READY_SECTION          = "READY_SECTION"
    REFINING_SECTION       = "REFINING_SECTION"
    LOGGING_LEVEL          = "LOGGING_LEVEL"
    SENTRY_DSN_COGS        = "SENTRY_DSN_COGS"
    # The leaf-or-compound check and applying a refiner's split: shapes off
    # unless true; a split only reported unless REFINE_SPLIT_DRY_RUN is false.
    BLOCKED_SECTION           = "BLOCKED_SECTION"
    REFINE_SPLIT_DRY_RUN      = "REFINE_SPLIT_DRY_RUN"
    REFINE_SPLIT_MAX_CHILDREN = "REFINE_SPLIT_MAX_CHILDREN"
    REFINE_TASK_SHAPES        = "REFINE_TASK_SHAPES"
    # Agent dispatch at the end of the sweep: off unless AGENT_DISPATCH is
    # true. The agent GitHub App only starts the caller workflow in a
    # target repository; its key is optional so the sweep runs without it.
    AGENT_APP_CLIENT_ID       = "AGENT_APP_CLIENT_ID"
    AGENT_APP_PRIVATE_KEY     = "AGENT_APP_PRIVATE_KEY"
    AGENT_DISPATCH            = "AGENT_DISPATCH"
    AGENT_DRY_RUN             = "AGENT_DRY_RUN"
    AGENT_EFFORTS             = "AGENT_EFFORTS"
    AGENT_MODEL               = "AGENT_MODEL"
    AGENT_MONTHLY_CAP_USD     = "AGENT_MONTHLY_CAP_USD"
    AGENT_RUN_TIMEOUT_MINUTES = "AGENT_RUN_TIMEOUT_MINUTES"
    AGENT_TIMES               = "AGENT_TIMES"
    AGENT_TASK_CAP_USD        = "AGENT_TASK_CAP_USD"
    IN_PROGRESS_SECTION       = "IN_PROGRESS_SECTION"
    REVIEW_SECTION            = "REVIEW_SECTION"
  }
}

# Not a queue consumer: a tick every minute that lists the watched Drive
# folders and asks the API for what it finds. The API's dispatch claims turn
# the repeats into one job per file, so this remembers nothing and a missed
# tick is caught by the next. Replaces the always-on Railway watcher-cog.
module "watcher" {
  source = "./modules/scheduled-worker"

  # Its workflows ask for write where they need it.
  repository_settings = { default_workflow_permissions = "read" }

  name                     = "watcher"
  github_repo              = "mini-app-polis/watcher-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  handler         = "watcher_cog.handler.lambda_handler"
  architecture    = "arm64"
  timeout_seconds = 50 # a tick is seconds; below the one-minute interval
  memory_mb       = 512

  schedule_interval_seconds = 60

  # One invocation per folder every minute, so a slow or failing folder
  # cannot spend the others' 50s or fail their tick. The names are
  # watcher-cog's get_watchers() names; an unknown one fails its invocation
  # loudly rather than watching nothing, and scripts/check_watcher_names.py
  # fails CI on one before it ships. All four ping the one Healthchecks
  # check, which only catches the schedule stopping; the error alarm below
  # is what notices a single folder failing.
  schedule_targets = {
    for name in ["dj-sets", "live-history", "wcs-notes", "voice-notes", "music-uploads"] :
    name => { watcher = name }
  }

  # deejay-cog's library job: watcher-cog's jobs.py asks the API for one
  # library-backfill run, and deejay-cog runs its library steps (the chunk
  # sizes are deejay-cog's settings, each step's mode an API feature flag).
  # Hourly: each step acts only on what changed and stays quiet when idle,
  # so a change resolves within the hour. Minute 41 keeps clear of the
  # reconcile at :11 and the sweep at :23.
  # The job name is watcher-cog's JOBS key; an unknown one fails loudly.
  #
  # deejay-cog's library reconcile, on its own schedule rather than inside
  # the backfill's run, so a write run has the worker's whole timeout:
  # hourly at minute 11, clear of the library job at :41 (the library queue
  # runs one message at a time). Its chunk and mode are deejay-cog's
  # settings.
  #
  # deejay-cog's new-music intake, hourly at minute 53 (clear of :11, :23
  # and :41): watcher-cog's jobs.py asks for one new-music run naming no
  # file. The music-uploads watcher claims each input file once per version,
  # so a file it already asked for (left past a run's cap, or moved back
  # into the input folder) is never asked for again; this ask is not
  # claimed, so such a file is taken in within the hour. A run that finds
  # the folder empty sends nothing.
  #
  # music-history-cog's set sweep (process-new-files), hourly at minute 33,
  # as well as whenever the dj-sets watcher sees a set: its repair pass
  # (the TIDAL backfill and missing playlists), the daily re-match at its
  # REMATCH_HOUR, SwingStation publishing and the playlist snapshots run
  # every sweep, new files or not, and without a schedule they waited for
  # the next upload. It is on the deejay queue, not the library queue, so
  # it shares no minute with the library jobs; an empty folder is an idle
  # run.
  #
  # The API's quiet sweep of its own faults, hourly: watcher-cog's jobs.py
  # calls POST /v1/signals/api-faults/quiet-sweep, which closes each 502,
  # 503 or 504 Issue whose route has gone SIGNAL_FAULT_QUIET_HOURS (the
  # API's setting, 24) without the fault. Hourly, so an Issue closes within
  # the hour after its quiet day; a 500's Issue is never closed by it.
  #
  # The site check, every minute: watcher-cog's sites.py requests the public
  # sites from here, outside the platforms that serve them, and pings one
  # Healthchecks.io check per site that answered. Its own rule because the
  # tick's five targets are all in use, and its own invocation so a slow
  # site holds up no folder. A site being down is not an error invocation,
  # so it never counts toward the error alarm below.
  cron_jobs = {
    "site-check" = {
      schedule_expression = "rate(1 minute)"
      event               = { job = "site-check" }
    }
    "library-backfill" = {
      schedule_expression = "cron(41 * * * ? *)"
      event               = { job = "library-backfill" }
    }
    "library-reconcile" = {
      schedule_expression = "cron(11 * * * ? *)"
      event               = { job = "library-reconcile" }
    }
    "new-music-sweep" = {
      schedule_expression = "cron(53 * * * ? *)"
      event               = { job = "new-music-sweep" }
    }
    "process-new-files" = {
      schedule_expression = "cron(33 * * * ? *)"
      event               = { job = "process-new-files" }
    }
    "api-fault-quiet-sweep" = {
      schedule_expression = "cron(23 * * * ? *)"
      event               = { job = "api-fault-quiet-sweep" }
    }
  }

  # Ten failed ticks in a row, not 3 of 5: an API deploy or restart fails a
  # few ticks and the next tick catches up, so only a sustained failure pages.
  error_alarm_window    = 10
  error_alarm_threshold = 10

  # On since 2026-09-26, after a hand-invoked tick queued live-history's
  # first sweep and a second answered it as already claimed. Overlap with
  # the Railway watcher is safe: the API's dispatch claims make the second
  # asker a no-op.
  enabled = true

  # Reads its own Doppler project, watcher-cog (README.md, "Doppler
  # layout"); the names below say which vault value each one references.
  ssm_parameters = {
    CSV_SOURCE_FOLDER_ID               = "CSV_SOURCE_FOLDER_ID"
    GOOGLE_CREDENTIALS_JSON            = "GOOGLE_CREDENTIALS_JSON"
    GOOGLE_DRIVE_VOICE_INBOX_FOLDER_ID = "GOOGLE_DRIVE_VOICE_INBOX_FOLDER_ID"
    LIVE_HISTORY_FOLDER_ID             = "LIVE_HISTORY_FOLDER_ID"
    # The silence detector: the one alert that fires when nothing is
    # invoking the function at all. Required, not optional.
    HEALTHCHECKS_URL_WATCHER = "HEALTHCHECKS_URL_WATCHER"
    NOTES_INPUT_FOLDER_ID    = "NOTES_INPUT_FOLDER_ID"
    WATCHER_COG_API_KEY      = "WATCHER_COG_API_KEY"
  }
  ssm_optional_parameters = {
    LOGGING_LEVEL   = "LOGGING_LEVEL"
    SENTRY_DSN_COGS = "SENTRY_DSN_COGS"
    # The new-music input folder, for the music-uploads watcher. Optional: a
    # required name with no value fails every watcher's cold start, while
    # watcher-cog skips the music-uploads tick when this is unset or empty.
    NEW_MUSIC_INPUT_FOLDER_ID = "NEW_MUSIC_INPUT_FOLDER_ID"
    # For the site check, which fails without it. Optional so that a missing
    # value fails that job alone, not every watcher's cold start.
    HEALTHCHECKS_PING_KEY = "HEALTHCHECKS_PING_KEY"
  }
}

# task-refiner-cog: reads a task and the code it names, and proposes what it
# should say. The repository was task-groomer-cog (github_repos.tf).
module "task_refiner" {
  source = "./modules/cog-worker"

  name                     = "task-refiner"
  github_repo              = "mini-app-polis/task-refiner-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  handler      = "task_refiner_cog.worker.lambda_handler"
  architecture = "arm64"

  # A job is one model run of up to 8 rounds, each a Messages request that
  # can take tens of seconds, plus reading repositories as zipballs held in
  # memory. The worker stops itself 20 s short of the timeout.
  timeout_seconds = 600
  memory_mb       = 1024

  # A job is a paid run, and a redelivered job would pay again. Each message
  # is delivered once: a run that fails is reported by the cog and the task
  # waits for its next change. A crash outside the run goes straight to the
  # dead-letter queue, whose alarm says so.
  max_receive_count = 1

  # A standard queue: refining one task does not wait on another. Two at a
  # time keeps the hourly batch (at most 5) quick without bursting the
  # model's rate limits. No reservation, so nothing is throttled into
  # spending its one delivery.
  max_concurrency = 2

  # Reads its own Doppler project, task-refiner-cog (README.md, "Doppler
  # layout"); the names below say which vault value each one references.
  ssm_parameters = {
    ANTHROPIC_API_KEY        = "ANTHROPIC_API_KEY"
    TASK_REFINER_COG_API_KEY = "TASK_REFINER_COG_API_KEY"
  }
  ssm_optional_parameters = {
    GITHUB_TOKEN              = "GITHUB_DASHBOARD_TOKEN"
    REFINER_MODEL             = "REFINER_MODEL"
    REFINER_MAX_ROUNDS        = "REFINER_MAX_ROUNDS"
    REFINER_MAX_INPUT_TOKENS  = "REFINER_MAX_INPUT_TOKENS"
    REFINER_MAX_OUTPUT_TOKENS = "REFINER_MAX_OUTPUT_TOKENS"
    REFINER_MONTHLY_CAP_USD   = "REFINER_MONTHLY_CAP_USD"
    LOGGING_LEVEL             = "LOGGING_LEVEL"
    SENTRY_DSN_COGS           = "SENTRY_DSN_COGS"
    # Splitting a task into children: off unless true.
    REFINER_SPLIT = "REFINER_SPLIT"
  }
}

# Rotates the fleet's secrets and records each rotation (rotator-cog). It
# writes new values into Doppler as the rotator Doppler service account:
# its role asks STS for a token naming it, which that account's identity
# trusts (doppler/oidc.tf), and trades it for a short-lived Doppler token.
# Until the identity's id is in place it uses the stored Doppler tokens,
# one per config, kept outside the prefix Doppler syncs (below).
# api-kaianolevine-com alone may enqueue its jobs (local.api_producers,
# account.tf).
module "rotator" {
  source = "./modules/cog-worker"

  name                     = "rotator"
  github_repo              = "mini-app-polis/rotator-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_base_url
  non_settings_names       = local.non_settings_names

  handler      = "rotator_cog.worker.lambda_handler"
  architecture = "arm64"

  # A job is one secret: mint the new value and hand it over in Doppler in
  # two phases, each followed by waiting for Railway to show the value and
  # for the redeploys to run, then verify and record. Those waits are
  # minutes, so Lambda's ceiling.
  timeout_seconds = 900
  memory_mb       = 256

  # Serialised: two rotations writing the same Doppler config would race.
  # FIFO with one message group, as deejay. One delivery: a rotation that
  # fails partway has left something half-rotated that needs a person, so
  # it is dead-lettered and alarmed rather than tried again.
  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 1

  # An incident is expanded by the worker into one rotation.job per secret,
  # sent to this same queue in its one message group so tier order holds.
  own_queue_url_variable = "ROTATOR_JOBS_QUEUE_URL"

  # The daily sweep, one message per Doppler config the rotator rotates:
  # each rotates what is due in that config. Anything urgent is
  # asked for on demand through the API instead.
  schedules = {
    for config in local.rotator_sweep_configs : "sweep-${config}" => {
      expression = "cron(0 14 * * ? *)"
      body       = jsonencode({ type = "rotation.sweep", version = 1, payload = { config = config } })
    }
  }

  # Where its Doppler identity and its Doppler and Railway tokens are: the
  # names only, never the values.
  environment = {
    DOPPLER_IDENTITY_PARAMETER  = local.rotator_doppler_identity_parameter
    RAILWAY_TOKEN_PRD_PARAMETER = local.rotator_railway_token_parameters.prd
    RAILWAY_TOKEN_DEV_PARAMETER = local.rotator_railway_token_parameters.dev

    # TURNSTILE_SECRET_KEY's rotation: the widget it belongs to, and where
    # the Cloudflare token that rotates it is. Neither identifier is secret.
    CLOUDFLARE_TURNSTILE_TOKEN_PARAMETER = local.rotator_cloudflare_turnstile_token_parameter
    CLOUDFLARE_ACCOUNT_ID                = var.cloudflare_account_id
    TURNSTILE_SITEKEY                    = cloudflare_turnstile_widget.kaiano_api.sitekey
  }

  # Reads its own Doppler project, rotator-cog (README.md, "Doppler
  # layout"); the names below say which vault value each one references.
  ssm_parameters = {
    ROTATOR_COG_API_KEY = "ROTATOR_COG_API_KEY"
  }
  ssm_optional_parameters = {
    LOGGING_LEVEL   = "LOGGING_LEVEL"
    SENTRY_DSN_COGS = "SENTRY_DSN_COGS"
    # The daily sweep rotates what is due only when this is true.
    ROTATOR_SWEEP_ROTATE = "ROTATOR_SWEEP_ROTATE"
    # It asks for a task per due manual secret only when this is true.
    ROTATOR_SWEEP_TASKS = "ROTATOR_SWEEP_TASKS"
  }
}

# The Doppler configs the rotator sweeps, one daily sweep each. It holds no
# Doppler token: it reaches both configs as its Doppler identity
# (doppler/oidc.tf), by an STS token traded at Doppler.
locals {
  rotator_sweep_configs = ["prd", "dev"]

  # The Railway tokens it redeploys the services that read a rotated secret
  # at boot with: project tokens, and a project token reaches one
  # environment, so one per config (prd is the production
  # environment, dev development). Values of the rotator's own in its
  # Doppler project's prd config, not references into the vault, so they
  # reach no other consumer; that config's sync puts them here. Not in the
  # module's ssm_parameters: the worker reads them when it redeploys, and
  # they never go in its environment.
  rotator_railway_token_parameters = {
    prd = "/mini-app-polis/rotator-cog/prd/ROTATOR_RAILWAY_TOKEN_PRD"
    dev = "/mini-app-polis/rotator-cog/prd/ROTATOR_RAILWAY_TOKEN_DEV"
  }

  # The Cloudflare token it rotates TURNSTILE_SECRET_KEY with, whose only
  # permission is Turnstile Sites: Edit. A value of the rotator's own, like
  # the Railway tokens, read by path when it rotates.
  rotator_cloudflare_turnstile_token_parameter = "/mini-app-polis/rotator-cog/prd/ROTATOR_CLOUDFLARE_TURNSTILE_TOKEN"

  # The id of the Doppler identity it trades STS tokens at, which
  # doppler/oidc.tf writes into the rotator-cog project's prd config, whose
  # sync puts it here. Not a secret; without it the worker reaches no
  # Doppler config.
  rotator_doppler_identity_parameter = "/mini-app-polis/rotator-cog/prd/ROTATOR_DOPPLER_IDENTITY"

  # What its STS tokens may say: Doppler's audience, ES384, five minutes.
  # The Doppler identity matches the same audience.
  rotator_doppler_oidc_audience = "https://api.doppler.com"
}

# Those parameters, by name, and nothing else outside the module's own
# grant. No KMS grant: they are SecureStrings under the AWS-managed aws/ssm
# key, as the synced ones are.
data "aws_iam_policy_document" "rotator_doppler_token" {
  statement {
    actions = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = [
      for name in concat(
        values(local.rotator_railway_token_parameters),
        [local.rotator_cloudflare_turnstile_token_parameter, local.rotator_doppler_identity_parameter],
      ) :
      "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${name}"
    ]
  }

  # A token naming its role, for Doppler alone. The Null check: ForAllValues
  # holds when the request names no audience at all.
  statement {
    actions   = ["sts:GetWebIdentityToken"]
    resources = ["*"]
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "sts:IdentityTokenAudience"
      values   = [local.rotator_doppler_oidc_audience]
    }
    condition {
      test     = "Null"
      variable = "sts:IdentityTokenAudience"
      values   = ["false"]
    }
    condition {
      test     = "StringEquals"
      variable = "sts:SigningAlgorithm"
      values   = ["ES384"]
    }
    condition {
      test     = "NumericLessThanEquals"
      variable = "sts:DurationSeconds"
      values   = ["300"]
    }
  }
}

resource "aws_iam_role_policy" "rotator_doppler_token" {
  name   = "rotator-doppler-token"
  role   = module.rotator.worker_role_name
  policy = data.aws_iam_policy_document.rotator_doppler_token.json
}

# The IAM users whose access keys the rotator rotates, by name. rotator-cog's
# secrets/inventory.yaml owns which they are (the iam_user of each
# aws-access-key entry); scripts/check_rotator_iam_users.py fails CI when
# this differs from it. Each is a user this root declares for one Railway
# service's long-lived key, none of them an identity that can change IAM.
locals {
  rotator_iam_users = {
    "api-deejaytools-producer-dev"      = aws_iam_user.api_producer["api-deejaytools-producer-dev"]
    "api-deejaytools-producer-prd"      = aws_iam_user.api_producer["api-deejaytools-producer-prd"]
    "api-kaianolevine-com-producer-dev" = aws_iam_user.api_producer["api-kaianolevine-com-producer-dev"]
    "api-kaianolevine-com-producer-prd" = aws_iam_user.api_producer["api-kaianolevine-com-producer-prd"]
    "db-backup-reader"                  = aws_iam_user.db_backup_reader
    "db-backup-writer"                  = aws_iam_user.db_backup_writer
    "db-poller"                         = aws_iam_user.db_poller
  }
}

# Mint, deactivate, delete and list those users' access keys, on their ARNs
# alone: nothing over any other user, nor over its own role or policies.
# Holding this, the rotator can act as any of them, so each user's own
# policy is the bound on what that means.
data "aws_iam_policy_document" "rotator_access_keys" {
  statement {
    actions = [
      "iam:CreateAccessKey",
      "iam:DeleteAccessKey",
      "iam:ListAccessKeys",
      "iam:UpdateAccessKey",
    ]
    resources = [for user in values(local.rotator_iam_users) : user.arn]
  }
}

resource "aws_iam_role_policy" "rotator_access_keys" {
  name   = "rotator-access-keys"
  role   = module.rotator.worker_role_name
  policy = data.aws_iam_policy_document.rotator_access_keys.json

  lifecycle {
    # The check script compares the names; this keeps each name the user's.
    precondition {
      condition     = alltrue([for name, user in local.rotator_iam_users : user.name == name])
      error_message = "A key of local.rotator_iam_users is not the name of the aws_iam_user it maps to."
    }
  }
}

# ── Development functions for the release check ─────────────────────────
#
# One development copy of each cog's worker, deployed from its repository's
# dev branch and read by the pipeline's release check, which invokes it
# directly (README, "Development environment for a cog"). Each mirrors its
# production block's handler, runtime, size and queue type (FIFO or not, so
# the development API's queue name matches), and differs in four ways:
#
#   - consume_queue = false: some of these cogs' Doppler dev values still
#     match production's (Drive folders, the board, the rotator's inventory,
#     paid keys), so none takes the development API's jobs. Those wait
#     unread, and the function acts only on what the release check sends it.
#   - no schedules: nothing in development runs on a clock.
#   - no send_queues: it hands nothing on to another function.
#   - no production-only environment: buckets, tokens and folder ids that
#     name production's are left out, or replaced by the shared dev Drive
#     tree's folder for the cog.
#
# Idle, each costs nothing.

locals {
  # Required in production, optional in development: credentials a
  # development function never uses (it makes no paid model call and never
  # works the board), and that development's vault leaves empty. A
  # development block moves them from its required parameters to its
  # optional ones, so its function still starts without them.
  development_optional_names = ["ANTHROPIC_API_KEY", "ASANA_ACCESS_TOKEN", "OPENAI_API_KEY"]
}

module "deejay_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.github_repo["music-history-cog"].repo_id

  name                     = "deejay-dev"
  deployment               = "development"
  consume_queue            = false
  github_repo              = "mini-app-polis/music-history-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "music_history_cog.worker.lambda_handler"
  architecture = "x86_64"

  timeout_seconds      = 600
  memory_mb            = 2048
  duration_alarm_ratio = 0.97

  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  # music-history-cog's folder in the shared dev Drive tree (scripts/dev_drive_tree.py),
  # in place of production's VirtualDJ history folder.
  environment = {
    SPOTIPY_REDIRECT_URI  = "http://127.0.0.1:8888/callback"
    VDJ_HISTORY_FOLDER_ID = "1MqD6D1Q4eqZss79e0ejULyxLXeuZqHRn"
  }

  ssm_parameters          = module.deejay.doppler_required_names
  ssm_optional_parameters = module.deejay.doppler_optional_names
}

module "transcription_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.transcription.repository_id

  name                     = "transcription-dev"
  deployment               = "development"
  consume_queue            = false
  github_repo              = "mini-app-polis/transcription-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "transcription_cog.worker.lambda_handler"
  architecture = "arm64"

  timeout_seconds = 900
  memory_mb       = 512

  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  # Its own intake bucket (plaud_email.tf), never production's. Only the
  # release check writes to it.
  environment = {
    PLAUD_INTAKE_BUCKET = local.plaud_intake_dev_bucket
  }

  ssm_parameters = {
    for name, source in module.transcription.doppler_required_names : name => source
    if !contains(local.development_optional_names, name)
  }
  ssm_optional_parameters = merge(module.transcription.doppler_optional_names, {
    for name, source in module.transcription.doppler_required_names : name => source
    if contains(local.development_optional_names, name)
  })
}

module "wiki_curator_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.wiki_curator.repository_id

  name                     = "wiki-curator-dev"
  deployment               = "development"
  consume_queue            = false
  github_repo              = "mini-app-polis/wiki-curator-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "wiki_curator_cog.worker.lambda_handler"
  architecture = "arm64"

  timeout_seconds = 900
  memory_mb       = 1024

  fifo              = true
  max_concurrency   = 2
  max_receive_count = 3

  ssm_parameters = {
    for name, source in module.wiki_curator.doppler_required_names : name => source
    if !contains(local.development_optional_names, name)
  }
  ssm_optional_parameters = merge(module.wiki_curator.doppler_optional_names, {
    for name, source in module.wiki_curator.doppler_required_names : name => source
    if contains(local.development_optional_names, name)
  })
}

module "task_manager_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.task_manager.repository_id

  name                     = "task-manager-dev"
  deployment               = "development"
  consume_queue            = false
  github_repo              = "mini-app-polis/task-manager-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "task_manager_cog.worker.lambda_handler"
  architecture = "arm64"

  timeout_seconds = 300
  memory_mb       = 256

  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  # No sweep schedule: a development sweep would work the real board.

  ssm_parameters = {
    for name, source in module.task_manager.doppler_required_names : name => source
    if !contains(local.development_optional_names, name)
  }
  ssm_optional_parameters = merge(module.task_manager.doppler_optional_names, {
    for name, source in module.task_manager.doppler_required_names : name => source
    if contains(local.development_optional_names, name)
  })
}

module "task_refiner_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.task_refiner.repository_id

  name                     = "task-refiner-dev"
  deployment               = "development"
  consume_queue            = false
  github_repo              = "mini-app-polis/task-refiner-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "task_refiner_cog.worker.lambda_handler"
  architecture = "arm64"

  timeout_seconds   = 600
  memory_mb         = 1024
  max_receive_count = 1
  max_concurrency   = 2

  ssm_parameters = {
    for name, source in module.task_refiner.doppler_required_names : name => source
    if !contains(local.development_optional_names, name)
  }
  ssm_optional_parameters = merge(module.task_refiner.doppler_optional_names, {
    for name, source in module.task_refiner.doppler_required_names : name => source
    if contains(local.development_optional_names, name)
  })
}

module "rotator_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.rotator.repository_id

  name                     = "rotator-dev"
  deployment               = "development"
  consume_queue            = false
  github_repo              = "mini-app-polis/rotator-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "rotator_cog.worker.lambda_handler"
  architecture = "arm64"

  timeout_seconds = 900
  memory_mb       = 256

  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 1

  # No sweep schedules, and none of production's token parameters or the
  # grants that read them (iam_rotator.tf): the development function can
  # rotate nothing.

  ssm_parameters          = module.rotator.doppler_required_names
  ssm_optional_parameters = module.rotator.doppler_optional_names
}

# music-catalog-cog's three functions in development. They share one release
# check, which runs as the fingerprint function's development deploy role;
# the grant below lets that role invoke the other two as well.
module "deejay_fingerprint_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.github_repo["music-catalog-cog"].repo_id

  name                     = "deejay-fingerprint-dev"
  deployment               = "development"
  consume_queue            = false
  github_repo              = "mini-app-polis/music-catalog-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "music_catalog_cog.fingerprint.lambda_handler"
  architecture = "x86_64"
  layers       = [aws_lambda_layer_version.fpcalc.arn]

  timeout_seconds      = 300
  memory_mb            = 1024
  duration_alarm_ratio = 0.97

  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  environment = {
    SPOTIPY_REDIRECT_URI = "http://127.0.0.1:8888/callback"
  }

  ssm_parameters          = module.deejay_fingerprint.doppler_required_names
  ssm_optional_parameters = module.deejay_fingerprint.doppler_optional_names
}

module "deejay_library_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.github_repo["music-catalog-cog"].repo_id

  name                     = "deejay-library-dev"
  deployment               = "development"
  consume_queue            = false
  github_repo              = "mini-app-polis/music-catalog-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "music_catalog_cog.library_worker.lambda_handler"
  architecture = "x86_64"

  timeout_seconds      = 900
  memory_mb            = 2048
  duration_alarm_ratio = 0.97

  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  environment = {
    SPOTIPY_REDIRECT_URI = "http://127.0.0.1:8888/callback"
  }

  ssm_parameters          = module.deejay_library.doppler_required_names
  ssm_optional_parameters = module.deejay_library.doppler_optional_names
}

module "deejay_intake_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.github_repo["music-catalog-cog"].repo_id

  name                     = "deejay-intake-dev"
  deployment               = "development"
  consume_queue            = false
  github_repo              = "mini-app-polis/music-catalog-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "music_catalog_cog.intake_worker.lambda_handler"
  architecture = "x86_64"

  timeout_seconds      = 600
  memory_mb            = 2048
  duration_alarm_ratio = 0.97

  fifo                 = true
  reserved_concurrency = 1
  max_receive_count    = 3

  environment = {
    SPOTIPY_REDIRECT_URI = "http://127.0.0.1:8888/callback"
  }

  ssm_parameters          = module.deejay_intake.doppler_required_names
  ssm_optional_parameters = module.deejay_intake.doppler_optional_names
}

resource "aws_iam_role_policy" "music_catalog_release_check" {
  name = "music-catalog-release-check"
  role = module.deejay_fingerprint_dev.deploy_role_name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = [module.deejay_library_dev.function_arn, module.deejay_intake_dev.function_arn]
    }]
  })
}

# watcher-cog in development. Production's is a scheduled-worker, ticking
# every minute; development has no clock, so this is a plain development
# function whose queue is left unread, there only for the release check.
module "watcher_dev" {
  source = "./modules/cog-worker"

  create_repository    = false
  github_repository_id = module.watcher.repository_id

  name                     = "watcher-dev"
  deployment               = "development"
  consume_queue            = false
  github_repo              = "mini-app-polis/watcher-cog"
  github_oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
  alert_email              = local.alert_email
  api_base_url             = var.kaiano_api_dev_base_url
  non_settings_names       = local.non_settings_names

  handler      = "watcher_cog.handler.lambda_handler"
  architecture = "arm64"

  timeout_seconds = 50
  memory_mb       = 512

  max_concurrency = 2

  ssm_parameters          = module.watcher.doppler_required_names
  ssm_optional_parameters = module.watcher.doppler_optional_names
}
