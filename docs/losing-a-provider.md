# Losing a provider

What stops when a provider is down or the owner is locked out of it, and what
to do in the first hour. GitHub has its own section in mini-app-polis/.github's
README, [A CI platform outage](https://github.com/mini-app-polis/.github#a-ci-platform-outage).

This page is public: it holds no account details and no recovery codes.

**First, for any of them:**

1. Look at the provider's status page. If it is their outage, wait. Do not
   deploy, rotate secrets or change settings during it.
2. If an event is on, go to the paper queue in api-deejaytools'
   [event-day runbook](https://github.com/mini-app-polis/api-deejaytools/blob/main/docs/EVENT-RUNBOOK.md#if-the-app-goes-down).
3. If you are locked out, stay signed in anywhere you still are: the browser
   on the other computer, and the command line. That is often the quickest way
   back in.
4. If someone else may have got in, treat its secrets as leaked: rotator-cog's
   [compromise runbook](https://github.com/mini-app-polis/rotator-cog/blob/main/secrets/README.md#compromise-runbook).

Most of these accounts are recovered through their email address. If that
inbox is lost too, recover it first.

| Provider | Stops | Keeps working |
| --- | --- | --- |
| [Cloudflare](https://www.cloudflarestatus.com) | Every site and both APIs, by every address people use. DNS and domain registrations are in the same account | The APIs, databases and workers run, but nothing can reach the APIs, so the workers cannot report back |
| [Railway](https://status.railway.com) | Both APIs, both databases and the backup jobs | The sites load, with no live data. The database dumps, which are in AWS |
| [AWS](https://health.aws.amazon.com/health/status) | Every background worker: song builds, Drive jobs, voice notes, evaluations, secret rotation. The alarms | Both APIs and the sites: check-in and the queue carry on. A new song waits to be built |
| [Doppler](https://www.dopplerstatus.com) | Changing or rotating a secret, and applying this repository | Everything running: each service already holds its values |
| [Clerk](https://status.clerk.com) | Signing in. People already signed in are out within about a minute, because their session cannot be renewed | Pages that need no sign-in, such as the live queue |
| [Google](https://www.google.com/appsstatus/dashboard/) | New songs, Drive sharing and the music library | Check-in and the queue. Music the DJ has already downloaded |

## Cloudflare

- **First hour:** there is no second way to the sites. The records and rules
  are all in this repository, but moving them to another DNS host means
  changing the domains' nameservers, which is done in the same account.
- **Locked out:** use a backup code. With none, sign in from a computer used
  before and choose *Try recovery*, which emails a code and checks the device
  ([steps](https://developers.cloudflare.com/fundamentals/user-profiles/account-recovery/)).
- **Cannot be recovered:** a domain whose registration is lost. Everything
  else is rebuilt from this repository.

## Railway

- **First hour:** if it is short, wait. If the project or a database is gone,
  follow db-ops'
  [Recovering a database](https://github.com/mini-app-polis/db-ops#recovering-a-database).
  Running the APIs somewhere else has never been tried.
- **Locked out:** use a recovery code
  ([Railway's page](https://docs.railway.com/access/multi-factor-authentication)).
  With none, ask on station.railway.com. Railway's staff there have removed the
  second factor after the owner proved who they were from the GitHub account
  linked to Railway, so keep that one safe.
- **Cannot be recovered:** anything written since the newest dump, if
  Railway's own point-in-time backups are gone too.

## AWS

- **First hour:** nothing to do for an event. Work that needs a worker waits:
  songs and Drive jobs keep their place and run afterwards. Other jobs sent
  during the outage fail and are sent again by hand.
- **Locked out:** sign in as the root user with another registered device, or
  prove who you are with the account's email and phone number
  ([steps](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_credentials_mfa_lost-or-broken.html)).
- **Cannot be recovered:** the dumps and the audit trail, if the account is
  gone. This repository rebuilds the rest, but Terraform's state is in AWS as
  well, so what lives outside AWS has to be imported again.

## Doppler

- **First hour:** nothing. Do not redeploy to "refresh" a value.
- **Locked out:** where the command line is still signed in, run
  `doppler mfa recovery` for a one-time code. Otherwise use a saved recovery
  code. **Doppler does not reset a lost second factor**
  ([their page](https://docs.doppler.com/docs/multi-factor-authentication)).
- **Cannot be recovered:** the vault, if every way in is lost. The values can
  be copied from Railway and AWS, which hold what each service reads, or
  minted again. rotator-cog's inventory says how for each one.

## Clerk

- **First hour:** nobody can check in or manage a session. Use the paper
  queue.
- **Locked out:** recover the account's email, then ask Clerk's support.
- **Cannot be recovered:** passwords and sign-in links, if the account is
  gone. Names, emails, songs and entries are in the database, but everyone
  would have to sign up again and be matched to their old records.

## Google

- **First hour:** DJs play from their downloaded copies. Songs uploaded
  during a short outage are kept and tried again.
- **Locked out:** <https://accounts.google.com/signin/recovery>. Do this one
  before the others if their email arrives there.
- **Cannot be recovered:** the music library. There is no second copy, by
  decision
  ([ADR-0022](https://github.com/mini-app-polis/ecosystem-standards/blob/main/docs/decisions/ADR-0022-deferred-architecture-changes.md)).
