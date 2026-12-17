# Deployment

One Fly app, `sarduty`, in `yyz`: one always-on machine with a volume at `/mnt/sarduty`
holding the SQLite database, and team logos saved before the file store (#109). Deploys
are manual. Beside the database, `sarduty_sample.db` is Coast Range SAR, the made-up team
agents' reports run on ([reports.md](reports.md#coast-range-sar)): rebuilt at every boot
and every night, so Litestream and backups leave it out.

It answers on two hosts, each with a Fly certificate (`fly certs list`): `sarduty.com`,
and `verify.sarduty.com` for checking ID cards. The verify host is a Cloudflare CNAME to
`sarduty.com`, DNS only: proxying would stop Fly issuing its certificate. Cloudflare warns
that this exposes the origin IP; it's Fly's shared edge, already public through
sarduty.com.

## Deploying

```sh
mise run deploy               # or: mise run deploy -- --verbose
```

From any worktree, after the PR is merged and CI is green. [bin/deploy](../bin/deploy)
deploys `origin/main`, never the branch you're on, from a clean throwaway worktree, so
local files can't reach the build. It holds `/tmp/sarduty-deploy.lock` while it runs:
several sessions merge and deploy the same day, and two deploys at once race on Fly, or
roll back each other's work. Hand deploys take the same lock (`mkdir` it, write who in
`owner`, remove it when done).

It tags each image `main-<sha>`, so the next run lists the commits and migrations it
ships, and stops when production already runs `origin/main`. It refuses, with one line,
unless the CI workflow passed on `origin/main`'s commit; `--force` skips that and the
already-live stop, for an emergency. Fly's full output goes to a
log named at the end; `--verbose` shows it as it comes, and the output is plain lines when
it isn't a terminal. `--wait` waits for another deploy's lock, and `--dry-run` stops
before Fly builds anything. A builder that loses DNS (`_api.internal`) gets one retry.

Each deploy records a GitHub deployment of that commit to `production` with your own `gh`
login, and so does a run that finds main already live and not yet recorded. Bunter reads
the newest one as what's live. A failed record only warns.

The [Dockerfile](../Dockerfile) builds a release;
[rel/overlays/bin/server](../rel/overlays/bin/server) starts it.

CI checks the build before a deploy does (#1182). **Release boots**, a required check,
builds the release, deletes the source it came from, boots it, and checks `/health` and
CheckTypst ([.github/scripts/boot-release](../.github/scripts/boot-release)), so a path
into the checkout (#931) fails there. `App.ReleaseFilesTest` checks that every file a
module embeds reaches the Docker build (#138). The **Docker** workflow builds the image
with no cache each Monday, and on a PR that changes the Dockerfile, `.dockerignore`,
`mix.lock`, or `config/` (#497).

Each app has its own Fly tokens in fnox, so a script or an agent never needs the full
login: `FLY_ACCESS_TOKEN=$(fnox get FLY_SARDUTY_DEPLOY_TOKEN) fly deploy`, and
`FLY_SARDUTY_SSH_TOKEN` for `fly ssh`, which is all it can do. They expire 2027-04-22;
make new ones with `fly tokens create deploy -a sarduty -x 4320h` (or `ssh`). People and
agents reach production through `bin/prod` ([production.md](production.md)).

**Logs go back about 7 days.** `fly logs` shows only the last 100 lines, so read a span
with [bin/fly-logs](../bin/fly-logs), which pages through Fly's logs API with
`FLY_READONLY_TOKEN`: `bin/fly-logs "2026-10-28 10:00" "2026-10-28 10:15" "error"`.
Fly's Grafana at fly-metrics.net searches the same 7 days by hand.

**Nothing in the build downloads through GitHub's release redirect with Erlang's
`:httpc`.** Since OTP 29 it refuses that redirect's 10 KB of headers, so a build that
compiles dependencies from scratch failed (#497). exqlite builds from the SQLite source
it ships, vix builds against Debian's libvips, and mdex downloads from its own Cloudflare
mirror (`config/config.exs`). A new dependency that downloads a precompiled binary needs
the same check: `fly deploy --build-only` after a change to `mix.lock` or
`config/config.exs` rebuilds everything.

**Migrations run at boot**, not as a release command: `App.Application.start/2` calls
`App.Release.migrate/0` before anything else. It starts its own 2-connection Repo; the
`Ecto.Migrator` child Phoenix generates for SQLite runs on the app's 5 and failed on a
fresh database, since SQLite prepares an ALTER TABLE against the connection's cached
schema. A migration that fails keeps the app from starting, so test migrations against a
copy of production data when they touch existing rows.

For a PR with a migration:

- Prefer additive changes: a new table, or a nullable column. The previous release ignores
  what it doesn't know, so going back to it needs no down migration.
- Run it up, down, and up again on a copy of the data (`sqlite3 <db> ".backup <copy>"`),
  and load the changed schema through Ecto after each up.
- To go back, deploy the previous release first. Roll the migration back afterwards, and
  only if you have to, with `App.Release.rollback(App.Repo, <previous version>)` through
  `bin/sarduty eval` in `bin/prod console`. The other order leaves the new code reading a
  column that is gone.

## Health check

`GET /health` returns 200 `ok` when the database answers `SELECT 1`, and 503 when it
doesn't ([Web.Health](../lib/web/health.ex), #106). It runs first in `Web.Endpoint`, so
it answers on any host, sets no cookie, and stays out of the request log and Honeybadger
Insights. `force_ssl` leaves it alone (`config/prod.exs`): Fly calls it on the machine
over plain HTTP.

Fly checks it every 15 s with a 5 s timeout (`[[http_service.checks]]` in
[fly.toml](../fly.toml)), after a 60 s grace period that covers boot and the migrations
it runs. `fly deploy` waits for the check to pass and reports a failed deploy when it
doesn't; it doesn't roll back. `fly checks list` shows the current state. Healthchecks.io,
through the sync's ping every 10 minutes, still alerts when the app or Oban is down
([d4h-sync.md](d4h-sync.md#monitoring)).

## Clustering

Two app servers must cluster: `Phoenix.PubSub` broadcasts reach only the server that
sent them, and `:global.trans` locks only its own server, without one (#1127).
[rel/env.sh.eex](../rel/env.sh.eex) sets it up before every `bin/sarduty` command, in
one of three modes:

- **On Fly**, when `FLY_APP_NAME` and `FLY_PRIVATE_IP` are both set: Fly's private IPv6
  network, the DNS name `sarduty.internal`, and a node name per image. It replaces
  `DNS_CLUSTER_QUERY`, ignores `NODE_IP`, and uses `RELEASE_COOKIE` when it's set,
  else the image's own cookie.
- **One node**, when `DNS_CLUSTER_QUERY` and `NODE_IP` are both unset or empty: the
  release's own node name and cookie, and no DNS lookups. A single server, or lagoon when
  Fly is down. `bin/sarduty rpc` still reaches it.
- **A cluster off Fly**, when both are set. Each server is `sarduty@<NODE_IP>`, so
  servers running different builds still join.

A cluster off Fly needs three variables on every server:

| Variable            | Value                                                      |
| ------------------- | ---------------------------------------------------------- |
| `DNS_CLUSTER_QUERY` | A private DNS name that gives every app server's address.  |
| `NODE_IP`           | The address that name gives for this server.               |
| `RELEASE_COOKIE`    | One secret, the same on every server. Without it, no boot. |

One without the other stops the boot, rather than running servers that each hold their
own locks. Write `NODE_IP` the way Erlang writes the address: IPv6 lowercase and
compressed, `fd00::5`, never `FD00:0:0:0:0:0:0:5`. An address with a `:` runs
distribution over IPv6. Every server uses the same IP family.

Servers talk on port 4369, Erlang's port mapper, and the distribution port 9100. Open both only between
the app servers on the private network, never to the internet: anyone holding the
cookie and reaching those ports runs code on every server. `RELEASE_COOKIE` is a
secret.

To check a running cluster, on each server:

```sh
bin/sarduty rpc 'IO.inspect(Node.list())'
```

It names every other server. `[]` means this one is alone.

## Database and backups

- **Litestream** replicates the database continuously to Cloudflare R2
  ([litestream.yml](../litestream.yml)). `bin/server` restores from the replica when the
  database file is missing, then runs `litestream replicate -exec`, which starts the app
  as its child. At a deploy Litestream passes Fly's SIGTERM to the app, waits for it to
  stop, then syncs the last writes before it exits; if the app stops, so does Litestream.
  `App.Repo` waits up to 30 s for SQLite's write lock. Litestream's metrics, such as
  `litestream_sync_seconds`, are in Fly's metrics; a sync that takes 1 s is Litestream
  waiting for the lock. The lock errors of #416 were exqlite's: before 0.42, a connection
  waiting for the lock froze any process that freed one of its statements, including
  the holder, and on our one CPU that froze the whole VM until the wait ran out.
- **Slow holds**: `App.Repo.SlowLog` names whatever holds the write lock over 5 s, while
  it holds it: the transaction's process and what it is running, and which OS process
  holds the lock (this app, Litestream, or another). It also reports statements over
  5 s, lock errors, and a stalled VM. Reports go to `/mnt/sarduty/repo_slow.log` first
  (`tail -50 /mnt/sarduty/repo_slow.log` in `bin/prod console`), then to the log and a
  `repo.slow` event in Honeybadger Insights, which drops events during a lock burst. It
  stays after #416: a 5 s hold is worth knowing about.
- **Snapshots** by hand: `bin/prod backup --why "…"` has the app write a consistent copy
  with `VACUUM INTO` (`App.Ops.Backup`), then tars it and the logos over `fly ssh` into
  `backups/` (gitignored), encrypted with age and stamped to the minute
  ([production.md](production.md)).
- **Deleting a team** (a SAR Duty admin's team page, `App.Operation.DeleteTeam`) first
  copies the team's rows to `/mnt/sarduty/deleted-teams/`, kept 7 days: a new file with
  every table and only that team's rows, written on its own connection with no write lock
  (`DeleteTeam.write_copy/3`). No other team's data is ever in it, logins included. The
  team's files in the store stay as long as the copy, and go with it. If
  the copy fails, nothing is deleted. The admins' email names the file and the
  team's id is in the `team_deleted` event. To put the team back, with every row's own id:
  `bin/prod fix restore-team <file> <team id> --why "…"`. It refuses when the team signed up again since. Tried on a copy of South Fraser: every
  row came back the same. A Records team is held in Records for the same 7 days: switch
  it on in Records' admin first, then restore.

## Changing production data

Only when asked, through `bin/prod fix` ([production.md](production.md)). A change with
no task yet gets one first, reviewed in its PR. Read the rows with `bin/prod query`
before and after, and say what changed on the issue or PR.
