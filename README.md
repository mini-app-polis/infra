# infra

All of mini-app-polis's AWS infrastructure, and its Cloudflare account, in
one Terraform root with one state:

- `state.tf` — the bucket this repository's own state lives in
- `account.tf` — one-per-account resources: the budget, the GitHub OIDC
  provider, outbound identity federation (STS tokens for services outside
  AWS), and the API's producer user
- `doppler.tf` — the role Doppler assumes to sync secrets into Parameter
  Store
- `ci.tf` — the roles this repository's workflow plans and applies with
- `cogs.tf` — one `module` block per pipeline cog, from
  `modules/cog-worker`: queue and dead-letter queue, the worker function
  and its event source mapping, alarms for a dead-lettered job, a stalled
  queue and a job nearing the function timeout, and the role the cog's CI
  deploys code through. watcher-cog is the exception: it has no queue and runs on a
  schedule, from `modules/scheduled-worker` — the function, an EventBridge
  rule, a failing-ticks alarm, and the same deploy role
- `database_backups.tf` — the off-platform backup bucket for the two
  production Postgres databases (versioned, Object Lock in governance
  mode, lifecycle by prefix), with a write-only user for db-backup and a
  read-only user for db-drill
- `database_metrics.tf` — the db-poller user, which may only publish
  under the `MiniAppPolis/Postgres` CloudWatch namespace, and each
  database's alarms (unreachable, connections, WAL archive), emailed
  through their own SNS topic
- `pipeline_metrics.tf` — the canonical pipeline's metrics, which
  api-kaianolevine-com publishes under `MiniAppPolis/Pipeline` with the
  producer key: the `mini-app-polis-pipeline` dashboard (each stage's
  duration and failure rate) and the alarm on a failing streak on main,
  emailed through its own SNS topic. Per-repository delivery figures are on
  Pipeline Health
- `audit_trail.tf` — the account's CloudTrail trail: management events in
  every region, plus every read and write of the database dumps, kept a
  year in its own bucket (see [Audit trail](#audit-trail))
- `observability.tf` — the CloudWatch dashboards: `mini-app-polis-services`
  for the APIs and cogs, `mini-app-polis-data` for the databases
- `cloudflare*.tf` — the Cloudflare zones, DNS, Pages projects, rules, bot
  management and Turnstile (see [Cloudflare](#cloudflare))
- `outputs.tf` — besides each cog's repository variables, a plan-time check
  that api-kaianolevine-com's six-hour dispatch claim window outlasts every
  cog's longest possible job
- `doppler/` — Doppler's layout: a project per consumer and its syncs, a
  separate root applied by `.github/workflows/doppler.yml` after the root's
  apply (see [Doppler layout](#doppler-layout))
- `scripts/doppler_references.py` — writes the references in those
  projects' configs
- `scripts/check_*.py` — CI checks that the values this configuration
  copies from other repositories still match their owners' main (see
  [Copied constants](#copied-constants))

Cog repositories own their **code** and deploy it (`lambda-deploy.yml`,
`UpdateFunctionCode` only). This repository owns everything else.

## State

Remote, in `s3://mini-app-polis-tfstate-400200465748/infra.tfstate`:

- **Versioned.** Every apply keeps the previous state. Roll back by
  restoring an earlier object version. Noncurrent versions expire after 90
  days, and the newest ten are always kept.
- **Locked** with S3's native lock file (`use_lockfile`), so no DynamoDB.
- **Encrypted** with SSE-S3; TLS-only bucket policy; public access blocked.
- **No secrets.** Worker secrets live in SSM Parameter Store, synced from
  Doppler, and are read by the function at cold start (the queue workers
  read them again at every invocation). Nothing secret is a
  Terraform variable, and the one Doppler config Terraform reads
  (mini-app-polis-pages / prd) holds only the Pages sites' public build
  values, so nothing secret is in state or in a plan.

Nothing on a workstation is load-bearing. A fresh machine needs the AWS CLI
profile, Terraform and this repository, and, to plan, a Cloudflare token in
`CLOUDFLARE_API_TOKEN` and a Doppler token in `DOPPLER_TOKEN` (the providers
read both from the environment).

## Bootstrap (once, already done if the bucket exists)

The bucket has to exist before `terraform init` can use it as a backend.
It is created by hand, then adopted by the `import` block in `state.tf`, so
Terraform owns its configuration from the first apply and no local state
file ever exists.

```bash
export AWS_PROFILE=miniapppolis

aws s3api create-bucket --bucket mini-app-polis-tfstate-400200465748 --region us-east-1

terraform init
terraform plan -out tfplan     # expect: 1 to import, 6 to add, 1 to change (the default tags on the imported bucket), 0 to destroy
terraform apply tfplan
terraform providers lock -platform=darwin_arm64 -platform=linux_amd64
```

The first apply used an `import` block in `state.tf` to adopt the bucket; it was removed afterwards. To bootstrap again from scratch, add it back:

```hcl
import {
  to = aws_s3_bucket.tfstate
  id = "mini-app-polis-tfstate-400200465748"
}
```

## Adding a cog

Add a `module` block to `cogs.tf`, list its secrets by name (their values go
in Doppler), pass it `non_settings_names = local.non_settings_names` (see
"Doppler layout"), add it to the `cogs` output and
`cog_max_in_flight_seconds` in `outputs.tf`, and merge. The apply creates the
cog's repository (`modules/github-repo`), `doppler/github.tf` gives it its
deploy variables (`doppler/` applies right after the root, above), and the apply job files a board task to confirm the new
alert subscription email (`scripts/file_sns_confirmations.py`): that click is
the one step left to a person. That script's call to `POST /v1/tasks` is
checked against the development API by a read-only contract suite
(`tests/contract`, run by the pipeline's `contract` stage on every commit).
`.github/workflows/contract.yml` runs the suite again when
api-kaianolevine-com's development API is deployed (`dev-api-deployed`).

A second function for an existing cog is another block with the same
`github_repo`, `create_repository = false` and the holding block's
`repository_id`. A cog whose repository `github_repos.tf` holds names it the
same way, by `module.github_repo["<repository>"].repo_id`. Each function
gets its own queue, so a long job on one holds up nothing on another, its own
output in `outputs.tf`, and its own pair of deploy variables in
`doppler/github.tf`, which deploy it from the cog's CI. The API derives the
queue's name from the block's `name`, as for every cog.

Which repository deploys which function:

| Function (`cogs.tf`) | Deployed by | Deploy variables |
| --- | --- | --- |
| `deejay` | music-history-cog | `AWS_DEPLOY_ROLE_ARN`, `AWS_FUNCTION_NAME` |
| `deejay-fingerprint` | music-catalog-cog | `AWS_FINGERPRINT_DEPLOY_ROLE_ARN`, `AWS_FINGERPRINT_FUNCTION_NAME` |
| `deejay-library` | music-catalog-cog | `AWS_LIBRARY_DEPLOY_ROLE_ARN`, `AWS_LIBRARY_FUNCTION_NAME` |
| `deejay-intake` | music-catalog-cog | `AWS_INTAKE_DEPLOY_ROLE_ARN`, `AWS_INTAKE_FUNCTION_NAME` |
| `deejaytools-worker` | deejaytools-worker-cog | `AWS_DEPLOY_ROLE_ARN`, `AWS_FUNCTION_NAME` |
| `deejaytools-worker-dev` (development) | deejaytools-worker-cog, from dev | `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_FUNCTION_NAME_DEVELOPMENT` |
| `evaluator-dev` (development) | evaluator-cog, from dev | `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_FUNCTION_NAME_DEVELOPMENT` |
| `deejay-dev` (development) | music-history-cog, from dev | `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_FUNCTION_NAME_DEVELOPMENT` |
| `transcription-dev` (development) | transcription-cog, from dev | `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_FUNCTION_NAME_DEVELOPMENT` |
| `wiki-curator-dev` (development) | wiki-curator-cog, from dev | `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_FUNCTION_NAME_DEVELOPMENT` |
| `task-manager-dev` (development) | task-manager-cog, from dev | `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_FUNCTION_NAME_DEVELOPMENT` |
| `task-refiner-dev` (development) | task-refiner-cog, from dev | `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_FUNCTION_NAME_DEVELOPMENT` |
| `rotator-dev` (development) | rotator-cog, from dev | `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_FUNCTION_NAME_DEVELOPMENT` |
| `deejay-fingerprint-dev` (development) | music-catalog-cog, from dev | `AWS_FINGERPRINT_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_FINGERPRINT_FUNCTION_NAME_DEVELOPMENT` |
| `deejay-library-dev` (development) | music-catalog-cog, from dev | `AWS_LIBRARY_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_LIBRARY_FUNCTION_NAME_DEVELOPMENT` |
| `deejay-intake-dev` (development) | music-catalog-cog, from dev | `AWS_INTAKE_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_INTAKE_FUNCTION_NAME_DEVELOPMENT` |
| `watcher-dev` (development, a `cog-worker` with its queue unread) | watcher-cog, from dev | `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT`, `AWS_FUNCTION_NAME_DEVELOPMENT` |
| every other cog | the cog's own repository | `AWS_DEPLOY_ROLE_ARN`, `AWS_FUNCTION_NAME` |

music-catalog-cog's three functions and music-history-cog's one kept
deejay-cog's function names, so their queues, alarms and the API's queue
names did not change when they moved (ecosystem-standards ADR-0020); each
reads its new repository's Doppler project. deejay-cog deploys nothing and
is archived: its repository stays in `github_repos.tf` with `archived = true`,
and its Doppler project is gone.

A cog may also have a development function: a second block of
`modules/cog-worker` with `deployment = "development"` and a name of its own
(`module.deejaytools_worker_dev`). It is deployed from the repository's dev
branch (the pipeline's `lambda-function-name-development`), reads the
repository's Doppler `dev` config from `/mini-app-polis/<repository>/dev/`,
and calls back to the development API as `KAIANO_API_BASE_URL_DEV`. The
root's `development_cogs` output lists them, for the dev syncs and the
`_DEVELOPMENT` deploy variables in `doppler/`.

## Development environment for a cog

Every cog gets enough in development to verify a release, not a full running
copy of production. The reference is deejaytools-worker-cog
(`module.deejaytools_worker_dev`). Each new cog gets the same five pieces:

1. **A development block** in `cogs.tf`: a second `modules/cog-worker` block
   with `deployment = "development"`, the name `<name>-dev`, the same
   repository (`create_repository = false`), `api_base_url` pointing at the
   development API, and the same `ssm_parameters`. Add it to the
   `development_cogs` output in `outputs.tf`. `doppler/github.tf` then gives
   the repository `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT` and
   `AWS_FUNCTION_NAME_DEVELOPMENT`. A development block has no schedules
   and no `send_queues`. Where the cog's Doppler dev values still match
   production's (Drive folders, the board, the rotator's inventory, paid
   keys), it also sets `consume_queue = false`. The development API's jobs
   then wait unread in its queue, and the function acts only on what the
   release check sends it. A development block takes its parameter names
   from the production block (`doppler_required_names`,
   `doppler_optional_names`), so the two never drift.
2. **Its Doppler dev config**: the repository's Doppler project's `dev`
   config holds the same names as `prd`, with development's values (the
   development API's key, dev Drive folders). It syncs to
   `/mini-app-polis/<repository>/dev/` (see "Doppler layout"). Production data
   is never referenced from `dev`.
3. **The release-check role**: a development block's deploy role may also
   invoke its function (`lambda:InvokeFunction`, development only). The
   pipeline's release check runs on `dev` as that role, so
   `release-check-role-arn` is the same `AWS_DEPLOY_ROLE_ARN_DEVELOPMENT`.
   Production's deploy role never invokes.
4. **The release check** in the cog's `ci.yml`: pass
   `lambda-function-name-development`, `aws-role-arn-development`,
   `release-check-role-arn` and `release-check-commands`
   (mini-app-polis/.github README, "Release-check stage"). The commands invoke
   the development function on checked-in fixtures and check the result. A
   cog that reads Google Drive makes one real round trip through its folder in
   the shared dev Drive tree. Everything else is stubbed: one real external
   call per run, on the success path, and negative paths stay in mocked
   tests. The check reports on the promotion pull request but never blocks it.
5. **Its dev Drive folder**, for a cog that reads Drive: a subfolder of the
   shared dev Drive tree, holding a couple of real samples, with its folder ids
   in the repository's Doppler `dev` config under the names the cog already
   reads.

The shared dev Drive tree is a shared drive, so that files the dev service
account uploads are owned by the drive. A person creates the shared drive
`mini-app-polis dev` once and adds the dev service account as a Content
manager.
`scripts/dev_drive_tree.py` prints that account's email, then finds or
creates one folder per cog at the drive's root and prints their ids. Running
it again creates nothing new.

```bash
doppler run --project mini-app-polis-secrets --config dev -- uv run scripts/dev_drive_tree.py --whoami
doppler run --project mini-app-polis-secrets --config dev -- \
  uv run scripts/dev_drive_tree.py --drive-name "mini-app-polis dev" music-history-cog transcription-cog
```

The Railway services (api-kaianolevine-com, api-deejaytools) need no
development function: each already has a development environment of its
own. On a push to dev their pipeline deploys to it and verifies `/health`
and `/version`. A smoke job then asks a protected route without a key and
expects a 401 with the error envelope, reporting on the promotion pull
request without blocking it. Last, the API dispatches each contract
consumer's live suite against development; each runs and reports in its
own repository. Production gets only the smoke test, since the contract
suites write data. The Railway cron services (db-ops) run in production only.

The Pages sites need nothing more either. On a push to dev each deploys
its dev branch and runs its `smoke` job against the development URL
(`SITE_URL_DEVELOPMENT`), and some also run their own e2e or contract suite
there. Like every check after the pipeline, these report on the promotion
pull request without blocking it.

An idle development function costs nothing. It only runs when the release
check or the development API calls it.

## Lambda layers

`layers.tf` holds the native binaries a function needs and its Python package
cannot carry: chromaprint's static `fpcalc`, for music-catalog-cog's
fingerprint function (`module.deejay_fingerprint`), and a static `ffmpeg`, for
deejaytools-worker-cog's function (`module.deejaytools_worker`). Lambda
unpacks a layer under `/opt`, and each binary is at `/opt/bin/<name>`, on the
function's `PATH`.

The binaries are not committed. `scripts/fetch_fpcalc.py` and
`scripts/fetch_ffmpeg.py` each download a pinned release, refuse it unless
its SHA-256 matches, and leave the binary in `build/`, where `layers.tf` zips
it. CI runs them before every plan and apply; run them once before planning
on a workstation:

```sh
python3 scripts/fetch_fpcalc.py
python3 scripts/fetch_ffmpeg.py
```

A new version changes the script's pin and `SHA256` together. Each layer is
keyed to its binary's hash, so an unchanged binary publishes nothing new.
A layer's zip is uploaded directly, which Lambda caps at 50 MB.

## rotator-cog's tokens

rotator-cog writes new secret values into Doppler, so its worker holds two
Doppler service tokens, one for the `prd` config and one for `dev`. They
live outside `/mini-app-polis/` (`terraform output
rotator_doppler_token_parameters`), so Doppler's sync role and the other
workers' grants never reach them; the `rotator-worker` role may read those
two parameters, its Railway and Cloudflare tokens (below), and nothing else
outside its own list.

They are put by hand, not declared in Terraform: Terraform reads a
parameter it manages back on every plan, decrypted, and `infra-plan` may
read no parameter but the alert address. Mint each token in Doppler, then:

```bash
export AWS_PROFILE=miniapppolis
read -rs -p "prd token: " token && printf '%s' "$token" | aws ssm put-parameter --name /rotator/DOPPLER_TOKEN_PRD --type SecureString --overwrite --value file:///dev/stdin; unset token
read -rs -p "dev token: " token && printf '%s' "$token" | aws ssm put-parameter --name /rotator/DOPPLER_TOKEN_DEV --type SecureString --overwrite --value file:///dev/stdin; unset token
```

It also redeploys the Railway services that read a rotated secret at boot,
with Railway project tokens of its own. A project token reaches one
environment, so there are two, `ROTATOR_RAILWAY_TOKEN_PRD` for production
and `ROTATOR_RAILWAY_TOKEN_DEV` for development. They are values in the
rotator-cog Doppler project's `prd` config, not references into the vault,
so no other consumer reads them, and its sync puts them in
`/mini-app-polis/rotator-cog/prd/` (`terraform output
rotator_railway_token_parameters`). The worker reads them by path when it
redeploys; they are not in its environment. Mint a token in Railway, then:

```bash
pbpaste | tr -d '\r\n' | doppler secrets set ROTATOR_RAILWAY_TOKEN_PRD -p rotator-cog -c prd > /dev/null
pbpaste | tr -d '\r\n' | doppler secrets set ROTATOR_RAILWAY_TOKEN_DEV -p rotator-cog -c prd > /dev/null
```

It rotates `TURNSTILE_SECRET_KEY` itself, through Cloudflare's rotate-secret
API, with `ROTATOR_CLOUDFLARE_TURNSTILE_TOKEN`: a Cloudflare token whose only
permission is Account > Turnstile Sites: Edit, held the same way in
`rotator-cog` / `prd` and read by path. Its environment names the widget
(`CLOUDFLARE_ACCOUNT_ID`, and `TURNSTILE_SITEKEY` from
`cloudflare_turnstile_widget.kaiano_api`). Mint the token in Cloudflare
(My Profile > API Tokens > custom token), then:

```bash
pbpaste | tr -d '\r\n' | doppler secrets set ROTATOR_CLOUDFLARE_TURNSTILE_TOKEN -p rotator-cog -c prd > /dev/null
```

## Doppler layout

The vault is two projects, each with `prd` and `dev`
(`doppler/vault_split.tf`): `mini-app-polis-secrets` holds what rotator-cog
rotates, and `mini-app-polis-settings` every other value. Every value is
edited there, once. Each consumer gets a Doppler project of its own, named
for its repository, whose configs hold only what it reads. Each value there
is a reference into the vault (`${mini-app-polis-secrets.prd.NAME}` or
`${mini-app-polis-settings.prd.NAME}`), named as the consumer's code reads
it, and the consumer's syncs carry only those. A change in the vault
re-syncs every config that references it. Spotify's and TIDAL's refresh
tokens are the values kept outside it (`doppler/spotify.tf`,
`doppler/tidal.tf`).

Which of the two projects a name is in is decided in one place. A secret
is every entry of rotator-cog's `secrets/inventory.yaml` whose kind is
rotated (machine-key, aws-access-key, generated, provider-api, manual),
with the names a rotation also writes (an entry's `id_var` and `also`
names, and the `_PREVIOUS` slot of each); every other name is a setting.
`scripts/doppler_split.py generate` applies that rule to the inventory and
writes the secret names to `doppler/vault_secret_names.tf.json`, the
`local.vault_secret_names` every reference in `doppler/` is sorted by. The
file is generated, never edited. When the inventory gains or loses a
rotated entry, regenerate it, commit it, and apply this root and the
references (below), so the name's references move with it:

```bash
INVENTORY=../rotator-cog/secrets/inventory.yaml   # a rotator-cog checkout
python3 scripts/doppler_split.py generate "$INVENTORY"
python3 scripts/doppler_split.py generate "$INVENTORY" --check   # exits non-zero when out of date
```

A consumer's config may also hold values of its own that are not
references, such as the rotator's Railway tokens (above), or a setting
only one environment of one service changes from its code default.
`scripts/doppler_references.py --prune` never deletes one.

The Lambda workers and this root have projects that sync to Parameter
Store. Each one's `prd` syncs to `/mini-app-polis/<repository>/prd/`; a
worker's `dev` holds the same references into the vault's `dev`, plus
any its local runs alone read (`local.worker_local_extras` in
`doppler/main.tf`), and syncs to `/mini-app-polis/<repository>/dev/` only
for a worker with a development function. This root's own project, `infra`, holds the alert
address `account.tf` reads.

Every Lambda worker and Railway service also gets `SETTINGS_ALLOWLIST`: the
comma-separated, sorted names of what it reads from
`mini-app-polis-settings`, so a service can log a setting's value only when
its name is listed. It holds names only, never a value, and never a name
from `mini-app-polis-secrets`. It is derived from the references, never
kept by hand. A worker's is in its function's environment: its module
names each of its `ssm_parameters` and `ssm_optional_parameters` whose
vault name is not in `local.non_settings_names` (`cogs.tf`), which reads
the secret names from `doppler/vault_secret_names.tf.json` and Spotify's
and TIDAL's from `doppler/spotify_names.tf.json` and
`doppler/tidal_names.tf.json`, the same files `doppler/` sorts its
references by. A Railway service's is a value of its own in each of its
Doppler configs, written by Terraform from that config's references
(`doppler/railway.tf`); a db-ops cron's branch config adds what it inherits
from its root. Like any change to a Railway config, a new list reaches the
service when it is redeployed (below). `terraform test` checks the
modules' derivation and `terraform -chdir=doppler test` the Railway
configs', against mocked providers.

Local runs use the same projects: each repository's `doppler.yaml` pins
its own project's `dev`, so `doppler run` sees what production sees, under
the same names. A repository whose project exists only for GitHub Actions
gets its `dev` in `doppler/local.tf`. The owner's own working sessions
read `owner-session` (`prd` and `dev`, also in `doppler/local.tf`), which
syncs nowhere and holds the keys a session signs in to the API with.

GitHub Actions reads the same way (`doppler/github.tf`). A repository's
secrets and variables are its project's `ci` environment, synced to the
repository: masked values as Actions secrets, unmasked ones as Actions
variables. A GitHub environment's are `ci-<name>` (infra's `production`).
What the whole organisation reads is the `github-org` project, synced to
organisation secrets and variables. A secret may also be composite, one
`NAME=value` line per vault value (`local.github_composites`): its value is
the lines' references joined, which Doppler resolves in place. infra's
`TERRAFORM_PLAN_ENV` (repository) and `TERRAFORM_APPLY_ENV` (`production`)
are, for the canonical pipeline's terraform-infra profile. Its Dependabot secrets, which runs started
by Dependabot read instead, come from `agent-github`'s `dependabot` config,
whose sync was made in the dashboard; its values are references too. Values this root produces (role ARNs,
function names) are not secrets and are written by Terraform; everything
else is a reference into the vault. Nothing in GitHub is set by hand.

`doppler/` declares the projects and their syncs. It is a root of its own,
with its own state, applied by `.github/workflows/doppler.yml`: CI calls it
after the pipeline on every push to main that passed, and it runs on demand
with `gh workflow run doppler.yml -R mini-app-polis/infra`. It plans, refuses
destroys and replacements unless the merged pull request carries the
`allow-destroy` label (as the root's apply does), applies, then writes the
references. Its Doppler access is the `infra-doppler` service account,
which manages every project. The job trades GitHub's OIDC token for a
short-lived token of that account's identity (`doppler/oidc.tf`), which
accepts only this repository's `production` environment, pinned by the
repository's immutable ids as the AWS roles are; its id reaches the
workflow as the Actions variable `DOPPLER_TERRAFORM_IDENTITY`. No Doppler
token is stored for it. On Doppler's Team plan any role that
can see a project can read its secrets, so this access reads the whole
vault; the control is the environment, which deploys only from main, as for
the root's AdministratorAccess apply role. The nightly drift check reads
the Pages values the same way, as `infra-pages-read` (a viewer of
`mini-app-polis-pages` / `prd` only), through `DOPPLER_PAGES_IDENTITY`, and
so do the canonical pipeline's plan and apply (its `doppler-identity`
input). The rotator worker reaches the vault without a stored token too: its
role asks STS for a token naming it (outbound identity federation,
`account.tf`), which the `rotator` service account's identity trusts
(`doppler/oidc.tf`), and trades it for a token of that account, a
collaborator on `mini-app-polis-secrets` prd and dev. The identity's id
reaches the worker through `rotator-cog` / `prd` as
`ROTATOR_DOPPLER_IDENTITY`. Terraform does not write the references
themselves, since a `doppler_secret` resource keeps the value its reference
resolves to in state. `scripts/doppler_references.py` writes them from
`doppler/`'s `references` output.

The same steps from the workstation, with the owner's Doppler login, are
for bootstrapping the identities themselves (their ids reach GitHub through
`doppler/`) and for when CI cannot run:

```bash
export AWS_PROFILE=miniapppolis
export DOPPLER_TOKEN="$(doppler configure get token --plain)"

terraform -chdir=doppler init
terraform -chdir=doppler plan -out tfplan
terraform -chdir=doppler apply tfplan

terraform -chdir=doppler output -json references | python3 scripts/doppler_references.py --create-missing
terraform -chdir=doppler output -json references | python3 scripts/doppler_references.py --create-missing --apply
```

The script prints what it would write and writes it only with `--apply`.
A reference to a name the vault does not hold is a declared setting missing
from the vault. Without `--create-missing` the script skips it, prints a
`skip … (not in the vault)` line, and exits non-zero, so a missing name never
goes unnoticed. With `--create-missing` it creates the name, empty, in the
vault config the reference names (printed as a `create` line; written only
with `--apply`), then writes the reference. A name already in the vault is
never overwritten or emptied, and `--prune` is unaffected.

A Railway service reads its Doppler config when it starts, so a name that
`--apply` adds to its config (a new reference, or a new name in the vault it
references) is not seen until the service is redeployed. Redeploy it by hand
afterwards, from the service's page in the Railway dashboard (Deployments >
Redeploy) or with `railway redeploy --service <name>` in the right
environment. Do this for each environment (`prd`, `dev`) whose config
changed.

A value changed by hand in `mini-app-polis-settings`' `prd` config needs no
redeploy by hand: the settings vault's webhook reports it to the API, which
redeploys the production services that read the name. Which services read
which name is `RAILWAY_SETTINGS_SERVICES`, written into
`api-kaianolevine-com`'s `prd` config by `doppler/railway.tf` from the
references; the API redeploys with `RAILWAY_REDEPLOY_TOKEN`. Secrets are
redeployed by the rotator instead, and `dev` waits for its next deploy.

Optional settings follow one convention. When a worker declares an optional
setting (a name in its `ssm_optional_parameters`), the name is added to the
vault empty, which `--create-missing` does. It is set later by editing the
vault value only. Empty means the code default applies, and each empty vault
name carries its code default in its Doppler note, written by hand (for
example `default: ["main"], set in code`). Code defaults are never copied
into vault values. Apply this
root after the root's apply when a worker's parameter list changes, since
it reads the root's `doppler_consumers` output.

A worker reads its own prefix, under the names its code reads, and its
grant covers that prefix alone. A new worker, or a new name in a worker's
`ssm_parameters`, needs this root and the script applied, and the sync run,
before the root's apply ships it: the root's plan role may not read
parameters, so nothing at plan time checks. Every name in the module's
`ssm_parameters` must be listed here (Doppler's own `DOPPLER_*` names sync
beside them and are ignored):

```bash
aws ssm get-parameters-by-path --region us-east-1 --path /mini-app-polis/<repository>/prd --query 'Parameters[].Name' --output text | tr '\t' '\n'
```

## Splitting the vault

The values came from `mini-app-polis-ecosystem` (`prd` and `dev`), the
single vault the two projects replaced. It has been deleted; `sort`, `copy`
and `snapshot` read it and are kept as the record of how the split was made,
and `verify` still checks every reference against a snapshot. `scripts/doppler_split.py` copies its values into the two
projects, by the same rule `generate` writes for `doppler/` (above), and
proves the move. None of its modes prints, logs or writes a value: they
report names, and the snapshot holds hashes.

```bash
export DOPPLER_TOKEN="$(doppler configure get token --plain)"
INVENTORY=../rotator-cog/secrets/inventory.yaml   # a rotator-cog checkout

# Which project each vault name goes to.
python3 scripts/doppler_split.py sort "$INVENTORY"

# Copy each value into its new project and config: a dry run, then --apply.
# Values the new project already holds unchanged are skipped, so it can be
# run again.
python3 scripts/doppler_split.py copy "$INVENTORY"
python3 scripts/doppler_split.py copy "$INVENTORY" --apply

# Before the references are written: the hash of every value each consumer
# config resolves to, kept locally.
terraform -chdir=doppler output -json references \
  | python3 scripts/doppler_split.py snapshot --out doppler-snapshot.json

# After: every reference points at the new projects (or spotify, the one
# value kept outside the vault), resolves, and hashes as it did.
terraform -chdir=doppler output -json references \
  | python3 scripts/doppler_split.py verify --snapshot doppler-snapshot.json --allow spotify
```

`generate`, `sort` and `copy` read the inventory with PyYAML
(`pip install pyyaml`); the rest is the standard library. A value in the vault that is a reference
into the vault (the vault's `dev` holds some as references to its `prd`)
is copied as a reference to the name's new home. `verify` exits non-zero
on any failure and names each failing name and config. Its unit tests run
with `python3 -m unittest discover tests`.

## Copied constants

Some values here are copies of ones another repository owns. The pipeline's
`lint` stage (`lint-commands` in `ci.yml`) checks each out from the owner's `main` — what it releases, as `main` is
what this repository applies — and fails when the copy has drifted:

| Copy | Owner | Check |
| --- | --- | --- |
| `local.dispatch_claim_window_seconds` (`outputs.tf`) | `CLAIM_WINDOW`, api-kaianolevine-com `src/kaianolevine_api/services/dispatch_claims.py` | `scripts/check_claim_window.py` |
| module `watcher`'s `schedule_targets` names (`cogs.tf`) | `get_watchers()`, watcher-cog `src/watcher_cog/config.py` | `scripts/check_watcher_names.py` |
| `local.dashboard_api_routes` (`observability.tf`) | `METRICS_ROUTES`, api-kaianolevine-com `src/kaianolevine_api/main.py` and api-deejaytools `src/api_deejaytools/main.py` | `scripts/check_api_routes.py` |
| `local.rotator_iam_users` (`cogs.tf`) | the `iam_user` of each `aws-access-key` entry, rotator-cog `secrets/inventory.yaml` | `scripts/check_rotator_iam_users.py` |

To change one, change the owner first and release it to its `main`, then
change the copy here. A change only on the owner's `dev` fails these checks
until it reaches `main`. Run a check locally against a clone of the owner:

```bash
python3 scripts/check_claim_window.py ~/git/api-kaianolevine-com/src/kaianolevine_api/services/dispatch_claims.py
python3 scripts/check_watcher_names.py ~/git/watcher-cog/src/watcher_cog/config.py
python3 scripts/check_api_routes.py ~/git/api-kaianolevine-com/src/kaianolevine_api/main.py ~/git/api-deejaytools/src/api_deejaytools/main.py
python3 scripts/check_rotator_iam_users.py ~/git/rotator-cog/secrets/inventory.yaml
```

## Making a change

1. Commit to `dev` and open a pull request to `main`. CI plans it with the
   read-only `infra-plan` role; the plan is the `plan` stage's job summary.
2. Merge. CI plans again on `main` and applies with `infra-apply`, in the
   `production` environment, then applies `rulesets/`. The merge is the
   approval: read the PR's plan before merging.

Nothing applies from `dev`, and `main` accepts changes only by pull request,
so `main` is always what is applied. Roles: `ci.tf`. Workflow:
`.github/workflows/ci.yml`, a caller of the canonical pipeline
(mini-app-polis/.github, profile `terraform-infra`). To apply `main` again
with no new commit (a Doppler value Terraform reads has changed), re-run
`main`'s last CI run.

A plan that destroys or replaces anything fails the pull request's `plan`
check, and the apply job refuses it too — those are the changes that cause
outages. If it is intended, label the pull request **`allow-destroy`**: the
check re-runs, lists exactly what goes, and passes; merging applies it.

### Break-glass

The admin IAM user on the workstation still works, for when CI cannot — a
broken role, a locked state:

```bash
export AWS_PROFILE=miniapppolis
terraform plan -out tfplan
terraform apply tfplan
```

Commit whatever that applied to `main` straight after, through a pull
request, or the next CI apply will undo it.

## Audit trail

`audit_trail.tf` records every management event and every object read or
write on the database backup bucket. Management events from the last 90
days can also be searched with `aws cloudtrail lookup-events`. Data events
(the dump reads) are only in the trail's bucket: one gzipped JSON file per
region per few minutes, under
`AWSLogs/<account>/CloudTrail/<region>/<yyyy>/<mm>/<dd>/`.

Who has read a dump, newest last:

```sh
mkdir -p /tmp/audit && aws --profile miniapppolis s3 sync \
  "s3://mini-app-polis-cloudtrail-$(aws --profile miniapppolis sts get-caller-identity --query Account --output text)/AWSLogs/" /tmp/audit --exclude "*" --include "*/us-east-1/*"
find /tmp/audit -name '*.json.gz' -exec gzip -dc {} + \
  | jq -r '.Records[] | select(.eventName == "GetObject") | [.eventTime, .userIdentity.arn, .sourceIPAddress, .requestParameters.key] | @tsv' \
  | sort
```

Expected readers: `db-backup-reader` (db-drill, monthly) and you. Anyone
else, or a source IP that is not Railway's or yours, is the finding.

## Cloudflare

Every zone is managed here (`cloudflare.tf`). CI authenticates with two
API tokens (My Profile → API Tokens → Create custom token), minted by hand
and kept in Doppler:

| Secret | Where | Permissions |
| --- | --- | --- |
| `CLOUDFLARE_API_TOKEN_READ` | repository secret, plan job; also the `CLOUDFLARE_API_TOKEN` line of the repository secret `TERRAFORM_PLAN_ENV` | every permission below at **Read** |
| `CLOUDFLARE_API_TOKEN` | `production` environment secret, apply job; also the `CLOUDFLARE_API_TOKEN` line of the `production` secret `TERRAFORM_APPLY_ENV` | every permission below at **Write** (Account Settings stays Read) |

`TERRAFORM_PLAN_ENV` and `TERRAFORM_APPLY_ENV` are the canonical
pipeline's: one `NAME=value` a line, composed in `doppler/github.tf` from
the same vault values, with `INFRA_APPLY_API_KEY` in the apply's. Their
`DOPPLER_TOKEN` is traded for GitHub's OIDC token as `infra-pages-read`
(the pipeline's `doppler-identity` input), not stored.

Account permissions: Account Settings, Account Rulesets, Account Filter
Lists, Bulk URL Redirects, Cloudflare Pages, Workers Scripts, Hyperdrive,
Turnstile. (Bulk redirect lists are read through Account Filter Lists;
Bulk URL Redirects alone is not enough.)

Zone permissions, on all zones in the account: Zone, Zone Settings, DNS,
Zone WAF, Single Redirect, Cache Rules, Workers Routes, Bot Management.

Registration, renewal and transfer stay in the dashboard and are in
neither token.

**Turning a Pages project's Git builds off.** Every Pages project here is
connected to its GitHub repository, and Cloudflare builds and deploys each
push: `main` to production, any other branch as a preview (`dev` serves at
`dev.<project>.pages.dev`, where the `dev.` domains point). A site whose
repository has moved onto the canonical pipeline (mini-app-polis/.github,
"Deploy stage") is deployed by the pipeline instead, which uploads the site
it built with `wrangler pages deploy`. Every site in
`cloudflare_pages_sites.tf` is one: its projects set
`production_deployments_enabled = false` and `preview_deployment_setting =
"none"` outright, so a site added there is deployed only by the pipeline. A
project in `cloudflare_pages.tf` opts in, in that same change, with:

```hcl
git_deployments = false
```

The plan shows the project's `production_deployments_enabled` going to
`false` and `preview_deployment_setting` to `"none"`, and nothing else. The
Git connection, the build settings, the domains and the variables stay, so
setting it back to `true` (or removing the line) returns the project to
building on push. Left out, it is `true`: nothing changes for a project until
its repository opts in. Order: merge this before the repository's pipeline
caller reaches `main`, or that release is deployed twice, once by each.

The pipeline's deploy needs its own token, kept in the site's repository as
`CLOUDFLARE_PAGES_API_TOKEN`: Account → Cloudflare Pages → Edit, and
nothing else. It is not one of the two tokens above.

The pipeline builds the site in GitHub Actions, not in Pages, so a site
whose bundle carries build-time values gets them as its repository's
Actions variables, from the same Doppler values its Pages project holds
(`doppler/github.tf`), along with `CLOUDFLARE_ACCOUNT_ID` and its pages.dev
addresses, `SITE_URL_PRODUCTION` and `SITE_URL_DEVELOPMENT`.

**The api-per-ip-burst block.** `api.kaianolevine.com` has one rate-limiting
rule (`cloudflare_rules.tf`): 50 requests per 10 s per IP, blocked for 10 s.
The Free plan's rule keys only on the IP and can't read headers, so it can't
tell an authenticated cog from anyone else. A Lambda run that sends many
requests at once (a library scan registering hundreds of files) passes it,
and Cloudflare answers 429 with its "Access denied | api.kaianolevine.com
used Cloudflare to restrict access" page. The API never sees those requests,
so Railway logs nothing. The shared API client (common-python-utils) sends a
request again after such a 429, on any path, because a request stopped at the
edge can't have been done. The limit stays as it is: it bounds scanners, and
callers wait it out.

## GitHub

The organisation's and its repositories' settings are managed here
through the GitHub provider. The fleet's GitHub Apps are created by hand on
the organisation (Settings → Developer settings → GitHub Apps), installed on
all repositories, with their client IDs and private keys kept in Doppler. CI
authenticates as one of the two infra Apps, synced by `doppler/github.tf`;
api-kaianolevine-com writes the Issues for detected problems as the signals
App, synced to its Railway service by `doppler/railway.tf`:

| App | Secrets | Where | Permissions |
| --- | --- | --- | --- |
| `mini-app-polis-infra-read` | `INFRA_READ_APP_CLIENT_ID`, `INFRA_READ_APP_PRIVATE_KEY`; the same values as `TERRAFORM_PLAN_APP_CLIENT_ID`, `TERRAFORM_PLAN_APP_PRIVATE_KEY` | repository secrets, plan jobs (pull request and nightly) | Repository: Administration **Read**, Contents **Read**, Environments **Read**, Metadata **Read**. Organization: Administration **Read** |
| `mini-app-polis-infra-write` | `INFRA_WRITE_APP_CLIENT_ID`, `INFRA_WRITE_APP_PRIVATE_KEY`; the same values as `TERRAFORM_APPLY_APP_CLIENT_ID`, `TERRAFORM_APPLY_APP_PRIVATE_KEY` | `production` environment secrets, apply job | Repository: Administration **Write**, Contents **Write**, Environments **Read and write**, Metadata **Read**. Organization: Administration **Write** |
| `mini-app-polis-signals` | `SIGNALS_APP_CLIENT_ID`, `SIGNALS_APP_PRIVATE_KEY` | api-kaianolevine-com's Railway service, production | Repository: Issues **Read and write**, Metadata **Read** |

Apps rather than fine-grained personal access tokens: an App acts
as itself rather than as the owner, its installation tokens last an hour
and are minted per run, and splitting read from write keeps the write
key out of every job a pull request can start, the same split as the
Cloudflare tokens. No App has a webhook. A permission is added to both
infra Apps, at Read and Write, when a resource's plan first needs it.

Every repository in the organisation is declared through
`modules/github-repo`, which holds the fleet's shape: public, main and
dev, secret scanning and push protection, merge options, Actions and
workflow-token permissions, the `protect-main` ruleset (no deletion
or force-push of the default branch, on every repository whether or not
it is on the canonical pipeline), and the `production` environment the
pipeline's production jobs run in, deployable from `main` only, with no
reviewers or wait timer (not on wcs-wiki, which has no CI, or .github,
whose profile deploys nothing). The environment's secrets are Doppler's
(`doppler/github.tf`), not held here. A repository can also require
pull requests into `main` with named checks passing, and name the GitHub
Apps that bypass that (`.github`: its release pushes as the promote App;
GitHub does not accept GitHub Actions itself as a bypass actor). A cog's repository comes with
its module block in `cogs.tf`, so adding the block creates it; every
other repository is listed in `github_repos.tf`. Each lists only how it
differs from that shape; they were imported as they were, so the first
apply changed nothing. A read-only default workflow token is a deliberate
difference, kept where a repository's workflows ask for write themselves.

**The pipeline's organisation ruleset.** `pipeline-main`
(`rulesets/`, `modules/pipeline-ruleset`) holds the default
branch of every repository on the canonical pipeline: a change arrives only
by pull request (no approving review), only once every review
conversation on it is resolved, so the reviewer's findings on a promote
hold it until each is resolved, and only once `required.yml` from
mini-app-polis/.github, at the current major's tag, has passed on it. That
workflow runs the shared secret scan, dependency audit and static analysis
in the target repository, which cannot remove or edit it. Which
repositories and which tag are read from `pipeline.yaml` on .github's
`main` (`on_pipeline`, `current_major`), so nothing here restates them:
with none on the pipeline there is no ruleset, and a repository added
there is held from the next apply. A repository declared without
`protect-main` (wcs-wiki) is never held. The promote App is the one
bypass, for a release's commit; GitHub runs ruleset workflows only on
pull requests, so `dev`, which takes direct pushes, is not held.

It is a root of its own, `rulesets/`, with its own state
(`rulesets.tfstate`), because GitHub serves an organisation ruleset, even
to read, only to a token with the organisation's Administration **write**
permission. In the main root every pull request's plan would need the
write App; instead only the apply job's `rulesets` step plans and applies
it, on every run from `main`, after the root (whose `pipeline_ruleset`
output it reads). A pull request only validates it, and the nightly drift
check does not cover it.

**Renaming a repository.** Change its name in its block (a cog's
`github_repo`, or its key in `github_repos.tf`) and add a `moved` block if
the block's address changes; the repository is renamed in place. Its
`dev` branch is not: `github_branch` is keyed on the repository's name, so
the apply replaces it, recreated from `main`, and every commit on `dev`
that `main` does not have leaves the remote (task-groomer-cog's rename,
MINI-751). Before the apply, note `dev`'s head (`git rev-parse
origin/dev` in a fresh fetch); after it, put that head back on top of
`main` from a clone that still has it, with no force push:

```bash
git fetch origin
git checkout dev
git reset --hard <dev's head before the apply>
git merge --no-edit origin/main
git push origin dev
```

Description, topics, other rulesets (infra's own `main`) and Actions
variables are not managed here. Merge options are set when a repository
is created but not held: GitHub shows them only to a caller with push
access, which the read App deliberately lacks. The write App has push
access (Contents **Write**, which it also needs to create a dev branch),
so the apply job reads their real values and an update to a repository
sends them back unchanged; without it, an apply would send them as
false and turn off every merge method.

## Why Terraform, not CloudFormation/SAM/CDK

The first decision record for the fleet's AWS foundation (region, one
queue and one function per cog, the Terraform choice) is
[docs/aws-foundation.md](docs/aws-foundation.md).

CloudFormation would hold state for us and roll failed updates back
atomically. Terraform was kept because:

- the infrastructure reaches past AWS — GitHub repository variables,
  Doppler, Cloudflare all have providers; CloudFormation covers AWS only;
- "CI owns the code, Terraform owns the configuration" is one
  `ignore_changes` line here, whereas CloudFormation expects code to ship
  through the stack, which means either widening CI's permissions or living
  with permanent drift;
- switching would rewrite working infrastructure to avoid one S3 bucket.
