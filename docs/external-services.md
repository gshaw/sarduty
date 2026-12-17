# External services

Every boundary the app crosses, what it needs, and what breaks without it. Environment
variables are read in [config/runtime.exs](../config/runtime.exs) unless noted, and
never in tests: those set their own values in `config/test.exs`, so `mix test` needs no
`.mise.local.toml`.

A SAR Duty site admin tests each one from Adminland › Integrations (#789, at
`/admin/integrations`): one real call per service, saved as an `integration_tested` event. A service added
here gets a row there, in `App.Operation.TestIntegration`.

## D4H

The system of record. Each team has an API host (its region) and a bearer token, both in
the database; there is no D4H environment variable. Access keys come from D4H personal
access tokens ([how to get one](https://help.d4h.com/article/377-obtaining-an-api-access-key)).
Reads are everywhere. Every write is a [change set](change-sets.md): attendance from the
door or an agent's proposal, and group membership adds and removes. See
[d4h-sync.md](d4h-sync.md).

## SAR Duty Records

A separate app at `records.sarduty.com` for teams without D4H, serving D4H's v3 API. A
Records team's API host is Records' host and its key a Records key, both in the database
like a D4H team's. The same adapter calls it, and a Records team's edits are writes
D4H doesn't have. See [records.md](records.md).

- `RECORDS_HOST` — dev only, optional: points SAR Duty at a local Records.
- `RECORDS_SARDUTY_KEY` — SAR Duty's own key for deleting a team in Records (#889), the
  same value as Records' `SARDUTY_KEY`. Unset, deleting a Records team is refused.

## Mapbox

[lib/app/adapter/mapbox.ex](../lib/app/adapter/mapbox.ex). Geocodes member addresses and
gets driving distances for the mileage report, saved so each is asked once (#230): a home
in `home_coordinates`, looked up again when the member's address changes, and a one-way
route in `route_distances`. It also draws the static maps on the team home
and activity pages. The activity form's place lists the team's own past places first,
from our database, then places from the Search Box API once an admin types 3 characters,
through the server (#610, [App.Operation.FindPlace](../lib/app/operation/find_place.ex)).
The team's location bookmarks name its past places, and typing finds a bookmark by its
title (#614).
Search Box bills per session, typing that ends in one pick, so the form keeps one session
token until a pick, and picking a past place makes no Mapbox call. The token is a query parameter, and it never reaches a browser: map
images come from `/maps/<key>` ([Web.MapImage](../lib/web/map_image.ex)), where the key
is a Mapbox path the app signed. The server adds the token, fetches the image, and passes
on Mapbox's cache header. Since every call comes from the server, the token can't have URL
restrictions: Mapbox checks those against the browser's `Referer`, so they block the
mileage report and the map proxy alike.

- `MAPBOX_ACCESS_TOKEN` — required in production, which won't start without it. Optional
  in dev: without it there are no map images, and the form lists no places. Tests set
  their own.

## Mail

Swoosh. Production sends through Cloudflare Email Sending's REST API with
[App.Adapter.CloudflareEmail](../lib/app/adapter/cloudflare_email.ex), since Swoosh's
own adapter doesn't say why a recipient is suppressed. Dev keeps every email in the Outbox at `/dev/outbox`
([outbox.md](outbox.md)), linked from the foot of every page, unless `DEV_SEND_EMAIL=true` and both variables below are set:
a dev database is often a copy of production, so real mail could reach real members. Tests
use `Swoosh.Adapters.Test`. Mail comes from
`noreply@sarduty.com`: login codes, and tax credit letters with the PDF attached. Login
is by emailed code, or texted when [Twilio](#twilio) is set up, so without mail most
people cannot log in. A session lasts until the browser closes, or 60 days with
"Remember me".

- `CLOUDFLARE_ACCOUNT_ID` — required in production.
- `CLOUDFLARE_EMAIL_TOKEN` — required in production. An account API token with only the
  **Email Sending: Edit** permission.

sarduty.com is onboarded under **Email Service > Email Sending** in the Cloudflare
dashboard, which added and locked the DNS records that authenticate its mail. Sending
needs the Workers Paid plan: 3,000 emails a month are included. The dashboard's
**Activity log** shows each message and whether it was delivered or bounced. A message
over 5 MiB, attachments included, is refused.

Reminders to reply to an activity (#444) come from the team's name and reply to the team
admin who sent them, through the API's `reply_to` field: Cloudflare refuses a Reply-To
header, and any header not on its allowlist fails the whole send. They carry
`List-Unsubscribe` and `List-Unsubscribe-Post`, which it allows, for a mail app's
one-click unsubscribe. Each is its own job, `SendReminderWorker`, so a refusal is tried
again over about an hour, and the page shows a reminder that never went as failed.
Updates about an activity (#609) go the same way, through `SendActivityUpdateWorker`,
with no unsubscribe headers: they are a team admin writing to the people on their
activity.

Emailing a tax credit letter waits for Cloudflare's answer, so the page says when it
didn't send (#155). Sending every eligible member's letter at once runs as an Oban job
(#202) that makes the letters, each with its own email job, retried over about two
hours. A letter keeps whether its email went, and its row says when it failed (#516).

### Email problems

Cloudflare keeps a suppression list: addresses it won't send to after a bounce or a spam
complaint. A send to one is refused with code 10205, and the refusal doesn't say why.
The adapter then reads the address's entries from the list (`GET
…/email/sending/suppressions?email=`, the same token). A block that never ends becomes
the member's `email_problem`:

| Cloudflare's reason        | `email_problem`   | Members missing details shows |
| -------------------------- | ----------------- | ----------------------------- |
| `hard_bounce`, no expiry   | `no_such_address` | Email (does not exist)        |
| `complaint`                | `spam_report`     | Email (marked as spam)        |
| anything else, or no entry | `blocked`         | Email (blocked)               |

A block that expires, such as a soft bounce (24 hours) or a general hard bounce (7
days), stays an ordinary refusal and nothing is saved.

All of it happens in `App.Mailer.deliver/2`, so no mail feature handles it:

- A refusal saves the problem on every member with that address, on every team, when the
  email went to that one address.
- An email built with `Mailer.to_member/2` carries the member's problem; when it goes
  out, the problem is cleared. This catches a block someone removed in Cloudflare.
- A new address from D4H clears it (`Member.build_changeset/2`).

The member counts in Needs attention's missing details item, and Members missing details
names the reason as the hint. Sending isn't blocked: Cloudflare refuses, the job retries
as usual, and `App.Worker.ErrorReporter` leaves it out of Honeybadger.

On Amazon SES the same two calls move to its bounce, complaint, and delivery events:
SES accepts a send to a suppressed address and drops it.

## Twilio

[App.Adapter.Twilio](../lib/app/adapter/twilio.ex) texts login codes, posting to the
Messages API with an API key. Optional: without all four variables the login page offers
no text, and a posted number goes back to the email form. The account is Andrew's, with a
number of its own for SAR Duty. D4H's callout number on the same account must not be
used: replies to it go to D4H, and a STOP to it would block D4H callouts too, since
Twilio honours STOP per sender number.

A number logs in only when it leads to exactly one email that may log in, from the
phones on current members. A code texted can't be entered as one emailed, or the other
way. `Web.LoginLimit` allows 3 texts per number per 15 minutes. Dev keeps each text in the
Outbox instead of sending it unless `DEV_SEND_SMS=true`, like `DEV_SEND_EMAIL`. Tests ignore the
variables and stub Twilio with `Req.Test`.

- `TWILIO_ACCOUNT_SID` — the account's `AC…` id.
- `TWILIO_API_KEY_SID` — an API key's `SK…` id. A restricted key that can only send
  messages is enough.
- `TWILIO_API_KEY_SECRET` — that key's secret, shown once when the key is made.
- `TWILIO_FROM_NUMBER` — the sending number in E.164, like `+16045550100`.

Not built yet: an inbound webhook for replies (`/webhooks/twilio/sms`, checking
`X-Twilio-Signature`). Until then leave the number's incoming message webhook empty.

## Apple Wallet

Signs member ID card passes ([BuildApplePass](../lib/app/operation/build_apple_pass.ex),
[Service.ApplePass](../lib/service/apple_pass.ex)) with a Pass Type ID certificate from
Gerry's Apple developer account. Signing runs the `openssl` CLI, which the Fly image
installs. Apple's WWDR G4 intermediate is public and lives in `priv/apple/`. All four
variables are optional: without them SAR Duty offers no pass.

- `APPLE_PASS_TYPE_ID` — `pass.com.sarduty.member-card`.
- `APPLE_TEAM_ID` — the developer account's team ID.
- `APPLE_PASS_CERTIFICATE` — the pass certificate, PEM text.
- `APPLE_PASS_PRIVATE_KEY` — its private key, PEM text.

The same certificate signs in to Apple Push Notification service
([App.Adapter.APNs](../lib/app/adapter/apns.ex)), which tells phones a pass changed.
Passes also call back to `/wallet/v1/…`, so those routes must stay public.

The certificate expires on 2027-10-30. Make a new one with
`asc certificates create --certificate-type PASS_TYPE_ID`, then update the secrets.
Gerry's copies of the certificate and key are in fnox as
`SARDUTY_APPLE_PASS_CERTIFICATE` and `SARDUTY_APPLE_PASS_PRIVATE_KEY`.
Passes already on phones keep working.

## Google Wallet

Sends member ID card passes to Google
([BuildGooglePass](../lib/app/operation/build_google_pass.ex),
[App.Adapter.GoogleWallet](../lib/app/adapter/google_wallet.ex)) as the
`sarduty-wallet@sar-duty.iam.gserviceaccount.com` service account, in Google Cloud
project `sar-duty`. The issuer account is in the
[Pay & Wallet Console](https://pay.google.com/business/console/) as "SAR Duty", where the
service account is a Developer. Setup is in #74. Both variables are optional: without
them SAR Duty offers no Google pass.

- `GOOGLE_WALLET_ISSUER_ID` — `3388000000023212691`.
- `GOOGLE_WALLET_SERVICE_ACCOUNT` — the service account's JSON key file, on one line.
  Gerry's copy is in fnox as `GOOGLE_WALLET_SERVICE_ACCOUNT`.

Until Google grants publishing access, passes say "[TEST ONLY]" and only the console's
users can save them. Dev and production share the issuer; ids carry the host, so they
don't collide.

## Clean up

[App.Adapter.CleanUp](../lib/app/adapter/clean_up.ex) cleans up a photo for Add a photo
([photos.md](photos.md#clean-up), #1031, #1181). It posts the photo to Gerry's headshot
service, [gshaw/headshot](https://github.com/gshaw/headshot) at headshot.gshaw.ca: a
Cloudflare Worker that finds the faces, levels the eyes, has Cloudflare Images cut the
person out, puts them on grey, and frames the finished ID photo, a 1024 px square.
SAR Duty uses that square as it is. Nothing is kept: the Worker stores and caches no
photo. The call is made while the person waits, and gives up after 30 seconds.

**Production runs with Clean up on** since 2026-12-12, with `CLEAN_UP_URL` and
`CLEAN_UP_KEY` set on Fly. The adapter has three modes, set by
`config :sarduty, App.Adapter.CleanUp, mode:`:

- `:off`, the default.
- `:headshot`, the real one, whenever `CLEAN_UP_URL` and `CLEAN_UP_KEY` are both set.
- `:stand_in`, for dev and tests: it cuts the photo to a centred square and reports 1
  face, with no service, so the whole flow can be tried.

Its variables, read by config/runtime.exs in dev and production:

- `CLEAN_UP_URL` — optional: the service's URL, `https://headshot.gshaw.ca/`.
- `CLEAN_UP_KEY` — optional: the service's key, sent as `Authorization: Bearer <key>`.
  In fnox as `HEADSHOT_KEY`; in production, a Fly secret.
- `CLEAN_UP` — dev only, optional: `CLEAN_UP=stand-in` turns the stand-in on unless
  both of the other two are set. Production and tests never read it.

The mode, in order: both `CLEAN_UP_URL` and `CLEAN_UP_KEY` set is `:headshot`; else, in
dev, `CLEAN_UP=stand-in` is `:stand_in`; else `:off`.

The service takes the photo's bytes as the body and answers 200 with JSON. SAR Duty
reads two fields: `jpeg`, the headshot as base64, and `faces`, the count in the photo as
taken. The others, such as `face`, the largest face's box, it ignores: the headshot is
finished, so nothing places it (#1181). It answers 401 without the key. Any other answer is an error, and the page says
Clean up did not answer. Without the service, nothing else breaks: the person places
the photo by hand.

## Litestream and Cloudflare R2

Litestream replicates `/mnt/sarduty/sarduty.db` to the `sarduty-db` R2 bucket in
[litestream.yml](../litestream.yml), using the account in `CLOUDFLARE_ACCOUNT_ID`.
Team logos on the same volume are not replicated. See [deployment.md](deployment.md).

- `R2_ACCESS_KEY_ID` and `R2_SECRET_ACCESS_KEY` — Fly secrets, from an R2 API token
  with **Object Read & Write** on `sarduty-db` only. Without them Litestream logs
  errors and the app runs without a backup. The app reads them too, to list the bucket
  for the backup test.

Litestream lists the bucket from its background loops, and each list is an R2 Class A
operation. At the defaults the two buckets passed R2's free million a month, so
`litestream.yml` runs the L0 retention check and the first compaction level every 5
minutes, not every 15 and 30 seconds (#810). Syncs stay every second.

Litestream 0.5 has no client-side encryption, so the replica holds readable data. R2
encrypts it at rest; reading it takes the bucket token or the Cloudflare account.

- The backup [age](https://age-encryption.org) key: `bin/prod backup` encrypts each
  local snapshot to its public half, written in `bin/prod`. The private half is in the
  password manager and fnox (`SARDUTY_BACKUP_AGE_IDENTITY`), and nothing decrypts a
  snapshot without it.

## Amazon S3

Files: organization logos today, photos next. The bucket is `sarduty-files` in Calgary,
`ca-west-1`, with its own IAM user that reaches only that bucket. Layout, kinds, and
lifecycle are in [files.md](files.md); the bucket and user are in the private
`sarduty-ops` repo.

- `FILES_BUCKET`, `FILES_ACCESS_KEY_ID`, and `FILES_SECRET_ACCESS_KEY` — Fly secrets,
  from fnox `AWS_SARDUTY_FILES_*`. `FILES_REGION` defaults to `ca-west-1`. Without
  them production has no file store: organization logos don't show, a new one isn't
  saved, and Integrations says Files is not set up here. Dev uses `sarduty-files-dev`
  when they're set, and `db/files/` when not.
- `FILES_VIRUS_CHECK = "on"` — in `fly.toml`: GuardDuty Malware Protection for S3 scans
  every new object in `sarduty-files` and tags it with its answer, which the app reads
  before the team sees a file (#1184). It must be on, with tagging, before a release
  with it deploys: without it every new file is refused after an hour, with an email to
  whoever added it and a Honeybadger report. Its setup is in `sarduty-ops`. Dev and tests
  have no check, so a file is clean at once.

## Healthchecks

Both optional. See [d4h-sync.md](d4h-sync.md#monitoring).

- `HEALTHCHECKS_URL` — the full refresh: every 10 minutes, whether each team has
  refreshed since 06:00 UTC.
- `HEALTHCHECKS_SYNC_URL` — the sync every 10 minutes.

## Honeybadger

Error reports and Insights (request, query, LiveView, and job timings), configured in
[config/config.exs](../config/config.exs). Errors come from the router
(`use Honeybadger.Plug`), crashed processes through the logger, and Oban jobs that fail
their last attempt through [App.Worker.ErrorReporter](../lib/app/worker/error_reporter.ex).
A team refresh with a missing or rejected D4H key cancels instead of failing, so it shows
on `/admin` and never reaches Honeybadger. Dev and test send nothing.

- `HONEYBADGER_API_KEY` — a Fly secret, read by the `honeybadger` library itself.
  Without it in production the app still boots, logs
  `Mandatory config key :api_key not set`, and reports nothing.

Any key whose name contains `key`, `token`, `code`, `password`, `secret`,
`authorization` or `cookie` is filtered before sending, at every level, for errors and
Insights events alike ([Web.HoneybadgerFilter](../lib/web/honeybadger_filter.ex)).
Structs are filtered too, since Honeybadger sends them as maps: a request in a crashed
process's context keeps only its method and path, never its headers or body; a LiveView
socket keeps only its view; a schema drops its `redact: true` fields; and a changeset
keeps only its errors. Attendance tokens, short
link codes and card codes are cut from paths, URLs and the referrer, the same way
[Web.RequestLog](../lib/web/request_log.ex) cuts them from Fly's request logs (#176).

## Claude API

[lib/app/adapter/claude.ex](../lib/app/adapter/claude.ex). AI writing: a team admin
describes a report and Claude writes its query (see [ai-writing.md](ai-writing.md)).
Requests run in the US (`inference_geo: "us"`). They carry the report language, the
team's names for things, the query, and the ask, never members or records. Adminland ›
AI writing picks the model and the monthly budget.

- `ANTHROPIC_API_KEY` — optional. A key from SAR Duty's own workspace in the Console org
  linked to Gerry's Max plan, so asks spend the plan's monthly API credit. In fnox as
  `SARDUTY_ANTHROPIC_API_KEY` and in Fly secrets. Without it, AI writing is off and the
  box never shows. With no bought credit and no auto-reload, asks stop when the credit
  is spent, and the box says AI writing is paused.

## Other secrets

| Variable          | Purpose                                                          |
| ----------------- | ---------------------------------------------------------------- |
| `SECRET_KEY_BASE` | Phoenix endpoint secret. Production only.                        |
| `CLOAK_KEY`       | Base64 AES-GCM key for credentials. Production only.             |
| `TEAM_LOGO_PATH`  | Directory for team logos. Read when a logo is used, not at boot. |
| `DATABASE_PATH`   | SQLite file. Set in `fly.toml`.                                  |
| `PHX_HOST`        | Public host. Set in `fly.toml`.                                  |
| `RELEASE_COOKIE`  | A secret shared by clustered servers. Needed off Fly.            |
| `NODE_IP`         | This server's private address in a cluster. Off Fly only.        |

Clustering off Fly is in [deployment.md](deployment.md#clustering). Phoenix's release
scripts and `fly.toml` set `PHX_SERVER`, `PORT`, `DNS_CLUSTER_QUERY`, and
`RELEASE_NAME`. `DATABASE_POOL_SIZE` defaults to 5. None of these is a secret;
`RELEASE_COOKIE` is.

Losing `CLOAK_KEY` makes every D4H and Records access key, Apple pass token, attendance
link, and short link target unreadable.
Dev and test use a key committed in `config/config.exs`.
