# A development block of modules/cog-worker (deployment = "development"):
# it loads its repository's dev parameters, says it is development, and
# reads its API's URL under the name the fleet's code reads outside
# production. Planned against mocked providers, so it reads nothing from
# AWS:
#
#   terraform init && terraform test

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{}"
    }
  }
}
mock_provider "archive" {}
mock_provider "github" {}

variables {
  github_oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
  alert_email              = "alerts@example.com"
  api_base_url             = "https://api.example.com"
  architecture             = "arm64"
  timeout_seconds          = 30
  memory_mb                = 256
  non_settings_names       = ["EXAMPLE_COG_API_KEY"]

  ssm_parameters = {
    EXAMPLE_COG_API_KEY = "EXAMPLE_COG_API_KEY"
  }
}

run "cog_worker_development" {
  command = plan

  module {
    source = "./modules/cog-worker"
  }

  variables {
    name                 = "example-dev"
    deployment           = "development"
    github_repo          = "mini-app-polis/example-cog"
    github_repository_id = 1
    create_repository    = false
    handler              = "example_cog.worker.lambda_handler"
    max_concurrency      = 2
  }

  assert {
    condition     = aws_lambda_function.worker.environment[0].variables["SSM_PREFIX"] == "/mini-app-polis/example-cog/dev/"
    error_message = "A development function loads its parameters from its repository's dev prefix."
  }

  assert {
    condition     = aws_lambda_function.worker.environment[0].variables["ENVIRONMENT"] == "development"
    error_message = "A development function's ENVIRONMENT is development."
  }

  assert {
    condition     = aws_lambda_function.worker.environment[0].variables["KAIANO_API_BASE_URL_DEV"] == "https://api.example.com" && !contains(keys(aws_lambda_function.worker.environment[0].variables), "KAIANO_API_BASE_URL")
    error_message = "A development function reads its API's URL as KAIANO_API_BASE_URL_DEV, and has no production URL."
  }

  assert {
    condition     = contains(flatten([for st in data.aws_iam_policy_document.deploy.statement : st.actions]), "lambda:InvokeFunction")
    error_message = "A development function's deploy role may invoke it, for the pipeline's release check."
  }
}

run "cog_worker_production_never_invokes" {
  command = plan

  module {
    source = "./modules/cog-worker"
  }

  variables {
    name                 = "example"
    deployment           = "production"
    github_repo          = "mini-app-polis/example-cog"
    github_repository_id = 1
    create_repository    = false
    handler              = "example_cog.worker.lambda_handler"
    max_concurrency      = 2
  }

  assert {
    condition     = !contains(flatten([for st in data.aws_iam_policy_document.deploy.statement : st.actions]), "lambda:InvokeFunction")
    error_message = "A production function's deploy role never invokes it."
  }
}

run "cog_worker_development_queue_left_unread" {
  command = plan

  module {
    source = "./modules/cog-worker"
  }

  variables {
    name                 = "example-dev"
    deployment           = "development"
    consume_queue        = false
    github_repo          = "mini-app-polis/example-cog"
    github_repository_id = 1
    create_repository    = false
    handler              = "example_cog.worker.lambda_handler"
    max_concurrency      = 2
  }

  assert {
    condition     = aws_lambda_event_source_mapping.jobs.enabled == false
    error_message = "A development block with consume_queue = false never takes the development API's jobs."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.queue_stalled) == 0
    error_message = "A queue left unread on purpose has no stalled-queue alarm."
  }
}

run "cog_worker_production_always_reads_its_queue" {
  command = plan

  module {
    source = "./modules/cog-worker"
  }

  variables {
    name                 = "example"
    deployment           = "production"
    consume_queue        = false
    github_repo          = "mini-app-polis/example-cog"
    github_repository_id = 1
    create_repository    = false
    handler              = "example_cog.worker.lambda_handler"
    max_concurrency      = 2
  }

  expect_failures = [var.consume_queue]
}
