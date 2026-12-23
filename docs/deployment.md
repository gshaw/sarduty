# Deployment

SAR Duty runs on two servers in two zones in AWS's Calgary region, behind Cloudflare,
with one Postgres database that has a standby in the second zone. Both servers run the
same release. Deploys are manual. How the servers, the network, and the database are built
is in a private repo, `sarduty-ops`; this page is what the app needs from them.

It answers on two hosts: `sarduty.com`, and `verify.sarduty.com` for checking ID cards.

## Deploying

```sh
mise run deploy
```

From any worktree, after the PR is merged and CI is green. [bin/deploy](../bin/deploy)
deploys `origin/main`, never the branch you're on. It swaps one server at a time, and a
server takes requests only once its new version answers `/health`, so no request is
dropped. If the new version doesn't start, the deploy stops and the old one still serves.

The [Dockerfile](../Dockerfile) builds a release;
[rel/overlays/bin/server](../rel/overlays/bin/server) starts it.

CI checks the build before a deploy does (#1182). **Release boots**, a required check,
builds the release, deletes the source it came from, boots it, and checks `/health` and
CheckTypst ([.github/scripts/boot-release](../.github/scripts/boot-release)), so a path
into the checkout (#931) fails there. `App.ReleaseFilesTest` checks that every file a
module embeds reaches the Docker build (#138). The **Docker** workflow builds the image
with no cache each Monday, and on a PR that changes the Dockerfile, `.dockerignore`,
`mix.lock`, or `config/` (#497).

People and agents reach production through `bin/prod` ([production.md](production.md)).

**Nothing in the build downloads through GitHub's release redirect with Erlang's
`:httpc`.** Since OTP 29 it refuses that redirect's 10 KB of headers, so a build that
compiles dependencies from scratch failed (#497). vix builds against Debian's libvips, and
mdex downloads from its own Cloudflare mirror (`config/config.exs`). A new dependency that
downloads a precompiled binary needs the same check: the **Docker** workflow rebuilds
everything.

**Migrations run at boot**, not as a release command: `App.Application.start/2` calls
`App.Release.migrate/0` before anything else. Both servers may start at once, so Ecto takes
a lock and the second waits. A migration that fails keeps the app from starting, so test
migrations against a copy of production data when they touch existing rows.

Two versions run at once during a deploy, and going back to the last release never undoes
a migration. So for a PR with a migration:

- The release before it must work with the new schema: a new table, or a nullable column.
  To remove a column, ship the code that stops reading it first, and drop it in the next
  deploy.
- Run it up, down, and up again on a copy of the data, and load the changed schema through
  Ecto after each up.
- A lock on a busy table stops every request that needs it. Add an index on a large table
  with `concurrently: true`, and a foreign key or a check with `validate: false` first.
- To go back, deploy the previous release. Roll the migration back afterwards, and only if
  you have to, with `App.Release.rollback(App.Repo, <previous version>)`. The other order
  leaves the new code reading a column that is gone.

## Health check

`GET /health` returns 200 `ok` when the database answers `SELECT 1`, and 503 when it
doesn't ([Web.Health](../lib/web/health.ex), #106). It runs first in `Web.Endpoint`, so
it answers on any host, sets no cookie, and stays out of the request log and Honeybadger
Insights. `force_ssl` leaves it alone (`config/prod.exs`): the proxy calls it on the server
over plain HTTP.

A deploy waits up to 2 minutes for it, which covers boot and the migrations it runs.
Healthchecks.io, through the sync's ping every 10 minutes, alerts when the app or Oban is
down ([d4h-sync.md](d4h-sync.md#monitoring)).

## Two servers

The servers don't talk to each other, only to the database. Anything both must agree on
lives there, so there is no Erlang cluster:

- **Live pages**: [App.PubSub.Postgres](../lib/app/pub_sub/postgres.ex) sends
  `Phoenix.PubSub`'s broadcasts through Postgres's `LISTEN` and `NOTIFY`. Broadcast an id
  and read the row again, never a whole record: every server's connection sees the message.
- **Locks**: [App.Lock](../lib/app/lock.ex). `run/2` is for work that waits on D4H or the
  file store. `hold!/1` is for a read and a write in one transaction that must not run
  twice at once. Never `:global.trans` or a process on one server.
- **Reads that decide a write**: Postgres lets transactions overlap. Two requests can both
  read "none yet" and both add one. Stop it with a unique index, `App.Lock.hold!/1`, or a
  row lock such as `Member.lock_by/1`.
- **Counts and limits** are rows, such as `App.RateLimit`'s.
- **Jobs**: Oban runs each job once, on either server, and one server at a time runs the
  schedule ([jobs.md](jobs.md)).

## Staging

Staging is the same release on the same servers, at `staging.sarduty.com`, with its own
database, files bucket and secrets. A `PHX_HOST` that starts with `staging.` turns it on
(`App.Staging`). The database's name has to have `staging` in it too, and production's
can't, or the app doesn't start. It holds a copy of production, so it is as private as
production.

- **It sends only to the people in `STAGING_SEND_TO`**, emails and E.164 numbers split by
  commas. An email with anyone else on it, and every other text, goes to the Outbox
  (`/admin/outbox`, SAR Duty admins only). With nobody listed it sends nothing. Its
  scheduled jobs run, so without the list each team would get its morning emails twice.
- **D4H is real**: a change made on staging to a team on D4H changes D4H. With On call on,
  staging also sends off call time by itself at every sync, so a copy of production must
  have On call switched off for every team before its jobs run
  ([d4h-sync.md](d4h-sync.md#off-call-times)).
- **Records is staging's own**, `RECORDS_HOST`. At boot every team on `records.sarduty.com`
  moves to it, before any job runs, and staging doesn't start without it. The adapter
  refuses to call production's from staging.
- **Left unset**: `HEALTHCHECKS_URL` and `HEALTHCHECKS_SYNC_URL`, which would hide that
  production stopped, `HONEYBADGER_API_KEY`, since staging's errors would look like
  production's, and the Apple and Google Wallet settings, since a pass here is the
  same pass as production's on a member's phone.
- Every page says Staging in its bottom corner, and search engines are told to keep out.
- **ID card checks don't work there**: `verify.staging.sarduty.com` has no certificate.
- **Passkeys don't work there**, since they belong to `sarduty.com`. Log in with a code.

[bin/copy-production](../bin/copy-production) fills it from Litestream's copy of production,
as often as wanted, without asking the server. Each time replaces all of staging in one transaction. Every
row is read back and compared, then loaded as the app loads it, with a `CLOAK_KEY` that
opens the copied access keys, or nothing is copied. Logins stay behind, and so do the jobs waiting in production, which would
otherwise run twice.

Production's own copy, once, goes into a database the app has never run on: within ten
minutes of starting, its schedule adds rows, and the copy refuses a table with rows. Run it
in a container of the release that was started without the app, then start the app.

## Database and backups

- **Connections**: the database takes 191 in all, from every app, and a deploy doubles an
  app's while it runs. `DATABASE_POOL_SIZE` is each server's. `App.SampleRepo` takes 2 and
  live pages take 1 more.
- **It checks the database's certificate**, from `DATABASE_CA_FILE`. The database refuses a
  connection with no TLS.
- **Text sorts by its bytes** and `lower()` knows accents, the same on a Mac, in CI, and in
  production (`C.UTF-8`). `App.SchemaTest` checks it.
- **Time zones** are the database's own copy. British Columbia stopped changing its clocks
  in November 2026, so after a Postgres upgrade check that this gives 05:00:
  `select '2027-01-15 12:00+00'::timestamptz at time zone 'America/Vancouver'`.
- **Backups**: the database can go back to any moment in its backup window, and a nightly
  encrypted copy is kept apart from it. Both last under 30 days, so a deleted team is gone
  within 30. Restoring is in `sarduty-ops`.
- **The sample database** is Coast Range SAR, the made-up team agents' reports run on
  ([reports.md](reports.md#coast-range-sar)): rebuilt at every boot and every night, and
  left out of backups.
- **Deleting a team** (a SAR Duty admin's team page, `App.Operation.DeleteTeam`) first
  copies the team's rows to a schema of its own in the same database, kept 7 days, with
  every table and only that team's rows. The team's files in the store stay as long as the
  copy, and go with it. If the copy fails, nothing is deleted. The admins' email names the
  copy and the team's id is in the `team_deleted` event. To put the team back, with every
  row's own id: `bin/prod fix restore-team <copy> <team id> --why "…"`. It refuses when the
  team signed up again since. A Records team is held in Records for the same 7 days: switch
  it on in Records' admin first, then restore.

## Changing production data

Only when asked, through `bin/prod fix` ([production.md](production.md)). A change with
no task yet gets one first, reviewed in its PR. Read the rows with `bin/prod query`
before and after, and say what changed on the issue or PR.
