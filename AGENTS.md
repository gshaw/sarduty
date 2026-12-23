# AGENTS.md

## Big picture

- SAR Duty is a **Phoenix 1.8 LiveView** app for search and rescue team managers. D4H is
  each team's system of record; SAR Duty copies it into its own **Postgres** database and
  builds what D4H doesn't: tax credit letters, mileage reports, attendance cleanup, and
  group qualification rules.
- It is multi-team. Team pages live under `/teams/:subdomain/…`, and every query that
  reads team data filters by `team_id`. URL rules and the URLs that can't move are in
  [docs/urls.md](docs/urls.md).
- Production is two servers and one Postgres database in AWS's Calgary region. See
  [docs/deployment.md](docs/deployment.md).
- Start with [docs/README.md](docs/README.md) for the map.

## Architecture & code organization

- **Web**: [lib/web/live/](lib/web/live) LiveViews, [lib/web/controllers/](lib/web/controllers),
  and [lib/web/components/](lib/web/components). A LiveView picks its layout with
  `use Web, :live_view_app_layout` (team and admin pages, and account settings),
  `:live_view_narrow_layout` (one task done with a phone or iPad in hand: logging in,
  an activity's scanner, scanning kit; see `/styles/layout`), or
  `:live_view_marketing_layout` (public pages) — see [lib/web.ex](lib/web.ex). Every
  layout imports the same shared components; a page imports the ones only it uses.
- **Navigation**: every page is in an area — a team's space, Adminland, or account
  settings. One space per team: team admins and members open the same URLs, and a
  person's role decides which pages they see. The top bar names the area with a team
  switcher on it, a side navigation lists its pages in sections, and an avatar opens the
  account menu. A new page in the side navigation is a line in
  [Web.Navigation](lib/web/navigation.ex); see [docs/navigation.md](docs/navigation.md).
  A new feature gets one home for team admins and members alike, never a copy on Your
  membership; [Where a feature goes](docs/navigation.md#where-a-feature-goes) has the
  rules.
- **Search**: the top bar's search reads the live tables, so new data needs nothing. A new
  team page for one record (`/teams/:subdomain/…/:id`) needs a kind in
  [Web.Search](lib/web/search.ex) or a reason in its `not_searched/0`; a test fails until
  it has one. See [docs/search.md](docs/search.md).
- **Production access**: [bin/prod](bin/prod) runs a task from [lib/app/ops/](lib/app/ops)
  in the running app and records the run there. It's the one way in, for people and
  agents. See [docs/production.md](docs/production.md).
- **Operations**: [lib/app/operation/](lib/app/operation) hold side effects and
  orchestration, one module per operation with a `call` entry point:
  `App.Operation.CreateTaxCreditLetter.call(…)`.
- **Adapters**: [lib/app/adapter/d4h.ex](lib/app/adapter/d4h.ex) fetches, with one struct
  per D4H resource in [lib/app/adapter/d4h/](lib/app/adapter/d4h), each with a `build/1`
  that maps the response, and [lib/app/adapter/mapbox.ex](lib/app/adapter/mapbox.ex).
  This is the only layer that knows an endpoint or a third-party JSON field name.
- **Models**: [lib/app/model/](lib/app/model) are Ecto schemas (`use App, :model`), with
  their queries as functions on the model.
- **View models**: [lib/app/view_model/](lib/app/view_model) are embedded schemas
  (`use App, :view_model`) that validate filter and form params.
- **View data**: [lib/app/view_data/](lib/app/view_data) bundle the read-only queries for
  one page.
- **Workers**: [lib/app/worker/](lib/app/worker) are Oban jobs: the D4H sync every 10
  minutes and the nightly full refresh, tax credit letters, pass updates, login codes,
  and pruning.
- **Fields and validators**: [lib/app/field/](lib/app/field) (`EncryptedString`,
  `TrimmedString`) and [lib/app/validate/](lib/app/validate).
- **Service**: [lib/service/](lib/service) are stateless helpers — `Service.Format`,
  `Service.Convert`, `Service.PDFLock`. No database, no HTTP.
- **Accounts**: [lib/app/accounts/](lib/app/accounts) is users who log in with a code,
  emailed or texted, or with a passkey ([docs/passkeys.md](docs/passkeys.md)), and no
  passwords, with `phx.gen.auth`-style sessions (`current_user` and
  `current_team`, not `current_scope`) and an admin flag. Access comes from D4H: a user
  reaches a team when their email matches a member D4H makes an Owner or Editor
  (`Team.get_managed_by/2`). Admins reach every team. On a team with member logins on,
  any current member logs in to the team's Dashboard and their own page, Your
  membership, `/teams/:subdomain/me` (`Member.get_logins/2`). A member in the team's
  Retiring group gets neither ([Retiring](docs/members.md#retiring)), nor does one with
  No access in D4H. Organization admins log in
  with their email alone, with no D4H match, and reach only their organization's space,
  `/orgs/:slug`, which shows each team's totals and never its people
  (`App.Model.OrganizationAdmin`; see [docs/organizations.md](docs/organizations.md)).
  Team pages are for team admins unless a LiveView says `access: :team` or `:member`. A
  member on a team page sends only the events it lists in `view_events` and
  `member_events`, and a team admin viewing as a member only its `view_events`. Opening
  a page to members has its own steps in
  [docs/members.md](docs/members.md#opening-a-page-to-members).

## External integrations (know where to look)

- **D4H v3 API**: [lib/app/adapter/d4h.ex](lib/app/adapter/d4h.ex). Each team has its own
  API host (region) and bearer token. Almost everything reads. Every write is a change
  set, applied by `App.Operation.ApplyChangeSet`: attendance from the door, group
  membership adds and removes, equipment on an activity, adding and changing activities,
  and a Records team's edits. See [docs/change-sets.md](docs/change-sets.md). How the
  local copy is kept fresh is in [docs/d4h-sync.md](docs/d4h-sync.md).
- **SAR Duty Records**: teams without D4H keep their records in a separate app,
  `records.sarduty.com`, that serves D4H's API. The adapter calls it like a D4H region;
  `D4H.records?/1` says which a team uses. See [docs/records.md](docs/records.md).
  Changed `lib/app/adapter/d4h.ex`? Run `bin/check-sarduty <this checkout>` in the
  `sarduty-records` repo. It runs this adapter against a throwaway Records and checks
  every call; a new call gets a check added there.
- **Mapbox**: geocoding and driving distances for the mileage report, and the static maps
  on the team home and activity pages, served through `/maps/`.
- **Cloudflare Email Sending** through Swoosh, with our own adapter in
  [lib/app/adapter/cloudflare_email.ex](lib/app/adapter/cloudflare_email.ex): mail in
  production. Dev keeps email and texts in the Outbox at `/dev/outbox` (docs/outbox.md).
- **Claude API**: AI writing. A team admin describes a report and Claude writes its query,
  with SAR Duty's checks as its tools ([lib/app/adapter/claude.ex](lib/app/adapter/claude.ex),
  [App.Operation.AskAI](lib/app/operation/ask_ai.ex)). Never a member or a record in a
  request; a test checks it. Adminland › AI writing sets who gets it, the model, and the
  monthly budget. See [docs/ai-writing.md](docs/ai-writing.md).

Every boundary, its credentials, and what breaks without it:
[docs/external-services.md](docs/external-services.md).

## Local setup & keys

- First-time setup is in [README.md](README.md). Secrets go in `.mise.local.toml`
  (gitignored); start from `.mise.example.toml`.
- Tests need no secrets: `config/runtime.exs` reads no environment variables in test.
  Never copy `.mise.local.toml` into a worktree to run them; it pulls every dev secret
  from fnox. Only `tools/dev-server.sh` copies it, because the dev server needs it.
- D4H tokens are not environment variables. Each team has one key, a D4H personal access
  token pasted into team settings, stored encrypted (Cloak) in the database.

## Trying a change

How the `try` skill, or a person, runs a PR to click through it.

- Run `devhost serve sd` from the PR's checkout. It stops whatever serves 4025 and runs
  `tools/dev-server.sh` there as a launchd job, which outlives your session (a background
  command stops at 2 hours). `devhost stop sd` ends it.
- The dev server is <https://sd.dev.gshaw.ca>, the URL it prints. Caddy on this Mac
  forwards it to 4025, which listens on 127.0.0.1 only, and the Mac and the phone both
  reach it. Give Gerry `https://sd.dev.gshaw.ca` to try a branch, never a ts.net address
  or a port. `mise run server` serves the same URL.
- Try things on the dev teams (`tools/dev-teams.exs`): Coast Range SAR (`coastrange`),
  Silver Basin SAR (`silverbasin`), and WESARA (`/orgs/wesara`), never a real team.

## Shell environment

- Developers on this project use Apple Silicon Macs, and Homebrew installs tools under
  `/opt/homebrew/bin`.
- When commands are run from GUI-launched environments, PATH may not include Homebrew.
  If `mise` is missing, prepend Homebrew to PATH before running shell commands:

```sh
if [ -d /opt/homebrew/bin ]; then
  export PATH="/opt/homebrew/bin:$PATH"
fi
```

## Developer workflow (repo-specific)

- Tooling is managed by `mise` (see `.mise.toml`). `mise run check` runs `hk fix --all`
  (formats and lints the Elixir, and formats and lints the Markdown through stet),
  then compiles with warnings as errors. `mise run lint` checks the same without changing
  files. `mise run test` runs the suite; `mise run ci` runs both. `mix precommit` is an
  alias for `mise run ci`.
- In an agent shell, Mix is `mise exec -- mix …`: `mix.exs` refuses an older Elixir.
- **Read the counts, not just the exit code.** Credo prints `N source files`, stet
  prints `files read: rumdl N`, and ExUnit prints `Result: N passed`. A
  green run over a handful of files checked nothing; if a count looks small, the checker
  is misconfigured rather than satisfied.
- CI runs `mise run -c ci-static-analysis` and `mise run test` on every PR
  ([.github/workflows/ci.yml](.github/workflows/ci.yml)). It skips both when it already
  passed on the same tree, such as a rebased PR or a push to main that matches its PR's
  green head, and still reports success. Don't merge on red.
- **Every commit runs the pre-commit hook** in [hk.pkl](hk.pkl): stet on the staged files
  (Markdown), then `mix format --check-formatted` and `mix credo --strict`. It
  only checks. When it fails, run `mise run check`, stage the fix, and commit again.
  stet writes the top of `hk.pkl` from `.stet.toml`; the repo's own steps go below its
  marker line. Markdown ignores go in `.stet.toml`, then `stet sync`.
- Never `--no-verify`. In Claude Code, `.claude/hooks/no-verify-guard` refuses it.
- **Deploys are manual**: `mise run deploy`, only when Gerry asks. The how is in
  [docs/deployment.md](docs/deployment.md).
  Bunter deploys with `mise run deploy`, on Gerry's Deploy or Ship, from a worktree of a
  merge commit with CI green.
- **Production data only through `bin/prod`** ([docs/production.md](docs/production.md)).
  Read tasks run whenever a question needs production; `bin/prod fix` only
  when asked. A question no task answers gets a task in a PR. The repo's hook refuses a raw
  shell on a server and `bin/prod console`, which is for people. Run `bin/prod` as one plain
  command, nothing chained, so a prompt shows only that command.
- Create migrations with `mix ecto.gen.migration name_with_underscores`. Migrations run
  when the app boots (`App.Release.migrate/0` in `App.Application.start/2`), in every
  environment — there is no release command.
- For agent-driven work, keep progress, decisions, and outcomes on the related GitHub
  issue or PR (prefer the PR when one exists).
- **A medium or large feature a team will notice adds a line to
  [CHANGELOG.md](CHANGELOG.md)**, under this week's heading (Monday to Sunday,
  `## Oct 26–Nov 1`); start the heading if it isn't there. One short line in Gerry's
  voice, with ⭐ only for a big feature. Leave out UI tweaks, small fixes, refactors,
  tests, experiments, and anything a team won't see. The file is public.
- **Bug issues** open with the three sections in
  [.github/ISSUE_TEMPLATE/bug_report.md](.github/ISSUE_TEMPLATE/bug_report.md) — **Steps
  to reproduce**, **Expected**, **Actual** — before any diagnosis. State the observable
  failure first; analysis and a proposed fix go after. Tracking and enhancement issues do
  not use this shape.
- **Bug fix PRs** get the `bug` label when they only fix a bug, and their body opens with
  the observable failure. A PR that mixes a fix with other work gets no label. Open an
  issue only when the fix doesn't ship in the same sitting (a reported bug, one that
  needs a repro, or one that can't be fixed now); it uses the bug report shape, and the
  PR closes it with `Fixes #N`.
- **Issue and PR bodies are not hard-wrapped.** One line per paragraph and let GitHub
  reflow — unlike the Markdown in this repo, which is wrapped. Numbered reproduction steps
  stay one step per line.
- **Branch naming:** `<slug>` (e.g. `group-rule-apply`), or `<issue>-<slug>` when a GitHub
  issue exists (e.g. `20-group-rule-apply`). kebab-case, 2–3 words, ≤ ~25 chars. T3
  Code names its worktree branches `t3/<slug>`; keep that name and don't rename a branch
  T3 created. Add no other prefixes (`claude/…`, `feature/…`).

## Tests

- ExUnit. `App.DataCase` for anything that touches the database, `Web.ConnCase` for
  controllers and LiveViews. Fixtures are `App.DataFixtures`
  ([test/support/fixtures/app_fixtures.ex](test/support/fixtures/app_fixtures.ex)) and
  `App.AccountsFixtures`.
- **Functional core, imperative shell.** An Operation that warrants tests exposes a pure
  function — values in, value out, no `Repo`, no HTTP, and `now` passed in rather than
  read. `call` loads the data, delegates, and writes back. Tests call only the pure
  function, with `use ExUnit.Case, async: true`. Reference:
  [BuildGroupRulePreview.plan/3](lib/app/operation/build_group_rule_preview.ex) and
  [its test](test/app/operation/build_group_rule_preview_test.exs).
- **Never call D4H or Mapbox from a test.** In tests every D4H request goes to
  `Req.Test` (`config/test.exs`), so stub it with `Req.Test.stub(App.Adapter.D4H, …)`; a call
  with no stub fails. Mapbox goes to `Req.Test` the same way. Oban runs with
  `testing: :inline`, so a test that enqueues a refresh runs it.
- LiveView tests use `Phoenix.LiveViewTest` and target element IDs (`has_element?/2`),
  not raw HTML.
- Test files mirror `lib/`: `lib/app/operation/x.ex` → `test/app/operation/x_test.exs`.
  What gets tested and why is in [docs/testing-strategy.md](docs/testing-strategy.md).

## When writing code

- **One module per file**, named after the module in snake_case. Folders are snake_case
  too.
- **New side effects go in an Operation**, not a LiveView `handle_event`. No LiveView
  calls the D4H or Mapbox adapter for data; keep it that way.
- **Every rule has one home**: the operation every entry point calls, as a pure
  function, or the model when many places share it. A page asks that function, never
  its own copy. See [Where rules live](docs/README.md#where-rules-live).
- **Shared code never asks whether a record belongs to one feature.** Name the idea on
  the shared model and let the feature supply it: logged time on `Activity`, not chore
  minutes (#848). `App.FeatureReachTest` lists every file outside chores and
  certificates that calls them, with why, and fails on a new one.
- **Background work follows [docs/jobs.md](docs/jobs.md).** A job when nobody waits for
  the answer or a retry would fix it; inline when the person needs it or it writes to
  D4H. Args are ids, never structs or personal data. Insert the job in the same
  transaction as its row, through the worker's `enqueue`. A failed send returns
  `{:error, reason}`, never `:ok`.
- **Every D4H write is a change set.** Build rows with `ChangeSet.propose!/2` and apply
  them with `ApplyChangeSet.call/4`. Never call D4H's write functions from anywhere
  else; a test fails if you do.
- **Only adapters know D4H's JSON**: `App.Adapter.D4HKeysTest` fails on its keys elsewhere.
- HTTP is `Req`; never `:httpoison`, `:tesla`, or `:httpc`.
- **Attended means `Attendance.attended/2`.** D4H marks a sign-up for a coming activity
  attending too, so never filter on `status == "attending"` to count attendance, hours,
  or years; start from `Attendance.attended(now)`, or `signed_up(now)` for what's
  coming. A test fails if a new file filters on it. When a rule like this is copied
  into many queries, give it one home and a test before changing it.
- **A retiring member is no longer a member.** Someone in the team's Retiring group
  can't log in, isn't a team admin, and is left out of counts, invites, reminders, and
  email. A new query that counts, contacts, or lets members in skips retiring members:
  `Member.counted_query/1` for counts and pickers, `Member.not_retiring_query/1` for
  logins, and `Member.managers_query/2` for team admins. `counted_query` also leaves out
  not-a-person members; nothing else does. A bot logs in, gets reminders, and is listed
  with its badge (#740). See [Retiring](docs/members.md#retiring) and
  [Not a person](docs/members.md#not-a-person).
- **SQL says its case, its blanks, and its order.** Rows with no `order_by` come back in
  any order, so a list people see always has one. Text matches in any case with `lower()` on both sides, and `LIKE` is
  `Service.Like.like_any_case/2`; `App.AnyCaseTest` fails on a bare `LIKE` or `NOCASE`.
  A search also ignores accents, with `Service.Like.fold/1`. A
  sort on a column that can be blank says where blanks go, such as `asc_nulls_first` or
  `desc_nulls_last`.
- **D4H ids live in `d4h_*_id` columns.** Foreign keys are local ids. Route params are
  local ids; D4H calls take the `d4h_*_id`.
- **Scope every team query, including joins and deletes.** Filter the member's or
  qualification's `team_id`, not just the row you started from, and look a record up
  through the current team before changing it — never by a bare id from the client.
- **Two servers run at once.** A read that decides a write needs a unique index,
  `App.Lock.hold!/1`, or a row lock, since another transaction can do the same between them.
  Nothing lives in one server's memory. See
  [Two servers](docs/deployment.md#two-servers).
- **Text columns are `:text`, and foreign keys are `deferrable: :initially_immediate`**;
  `App.SchemaTest` fails on others.
- **Files go in the file store, never the database**: `App.Adapter.FileStore`, with keys only
  from `FileStore.key/5`. A test fails on a new `:binary` schema field. See
  [docs/files.md](docs/files.md).
- **Cloak is for credentials**: D4H access keys and pass tokens use
  `App.Field.EncryptedString`. Personal data such as member contact details and letter
  text is plain; backups are encrypted
  ([docs/deployment.md](docs/deployment.md#database-and-backups)). Give
  personal fields `redact: true`, so error reports leave them out;
  `App.Model.RedactFieldsTest` fails on a field whose name says it might hold one.
- **Times are stored in UTC** and shown in the team's zone with `Service.Format`
  (`Service.Format.date_long(datetime, team.timezone)`).
- **Every value people read has a formatter in `Service.Format`**: dates, durations,
  days (`days/1`), distances (`km/1`), and counts. Work numbers out in `Service.Convert`
  (`days_until/2` rounds up). Never write a number and its unit by hand; a source test,
  `test/service/format_usage_test.exs`, fails on `{days} days`. No formatter fits? Add one,
  and a row on the style guide's Values page (`/styles/values`), which a test keeps complete.
- **Text people read follows [docs/writing.md](docs/writing.md).** Any page copy, button,
  label, hint, error, flash, email, PDF, or pass text you write or change uses its rules
  and its glossary terms. Run its checklist before you commit.
- **The look comes from the design system**, shown at `/styles`. Colours, type sizes,
  and spaces are tokens in [assets/css/tokens.css](assets/css/tokens.css), with light and
  dark values. Classes speak the same names. Spaces are Tailwind's numbers, but only the
  guide's 8: 1, 2, 3, 4, 6, 8, 12, and 16 (`mt-6` is `--sp-6`, 24px). A colour is the
  property and its token (`text-text-muted`, `bg-surface-alt`). Anything else, like
  `mt-5`, `mt-10`, or `text-zinc-600`, builds nothing, and
  `test/web/design_system_test.exs` fails on it.
- **A table uses the standard columns** (#740): Member, Activity, Item, Qualification,
  Group, Where, Date, Expires, Hours, and Last attended, each a cell in
  [Web.Components.Columns](lib/web/components/columns.ex) under that label. A member
  column on a page members can open passes standings from
  `Standing.visible_by_member/4`; a team admin page can pass `Standing.by_member/3`.
  `/styles/table` shows
  them, and `Web.StandardColumnsTest` fails on one built by hand. A column that recurs
  on a second page becomes the next one.
- **A table that filters keeps its columns put** (/styles/table#fit). One column takes
  the rest; every other column fits its longest values (`fit`, with `date_fit/2` and
  the other fits in `Web.Components.Columns`) or takes a set share, such as `w-1/3`.
  `Web.TableFitTest` fails on one that doesn't.
- **A table counts its rows** (/styles/table#count): `<.row_count>` over it, counting
  `length(rows)`, which shows from 6 rows. Headings and tabs carry no number.
  `Web.RowCountTest` fails on a table with neither the line nor a reason in the test.
- **One answer from a list is `type="select"`** (/styles/forms#select). It draws a
  select up to 12 options and the combobox past that, by itself, so never count options
  or pick a combobox because a list might grow. `type="combobox"` is for a box that
  starts empty to find something to add, free text, or hints. A menu with its label
  inside is `<.filter_menu>`. `Web.SelectTest` fails on a `<select>` written by hand.
- **Everything on a page has a slot** (/styles/page-slots), and every slot starts at the
  leading edge of its column. Nothing sits beside a title or a heading. A table's Add
  goes under it in `<.page_actions>`, first, then the other actions, all buttons. The
  first action row above a page's content gets a blue first button, unless the page
  already has a blue or green button (`primary` on that row); every other action is
  gray, and a green `<:add>` only adds the row without leaving the page. Filters take a row of their own; the count line is on the table. What you do to
  a record on a page with a sidebar goes in the sidebar's Actions. Only a row keeps its
  button at the trailing end: a table row, and the activity panel's Take attendance.
  `Web.Components.PageActionsTest` fails on an arrow link in a row, a blue that isn't
  the page's first row or shares it with another blue or green, a green Add that opens
  a page, and anything beside a heading.
- **Reach for a component or a class before utilities.** Banners, warning text, empty
  states, the error summary, and the result band are components; `.hint`,
  `.lead`, `.action`, `.card`, `.media`, `.code-block`, and `.small-print` are
  classes. Utilities on the scale are for one-off layout only.
- **An email or phone number people use to reach someone is `<.email>` or `<.phone>`**,
  with its copy button (and `call_and_text` where they may call now). One that says who
  did something, or sits in a sentence, is text.
- **Space groups things, not boxes.** A `.card` is for tiles in a grid, such as a
  dashboard, or a result set apart from its page. Never a sidebar's sections, and never
  two topics in one box. See `/styles/card`.
- **The style guide's examples are the app's own components**, styled only by `app.css`.
  Its own stylesheet is just its frame. A new shared component gets its own page under
  Components, listed in `Web.StyleGuideHTML.groups/0` A to Z, with an example and when to
  use it. A pattern renders the same component the page does, never a copy of its markup.
- Buttons are `<.button variant={:success} size={:sm}>`; give it `navigate` or `href` for a
  link styled as a button. Badges are `<.badge kind={:incident}>`. Both check their values
  at compile time, so never write `class="btn btn-success"` or `class="badge"` by hand.
- **A PDF SAR Duty makes opens in the browser, in the same tab** (/styles/downloads):
  send it with `Web.PDFResponse.send_pdf/3`, and link it with no `target` or `download`.
  Everything else saves. `Web.PDFLinkTest` fails on one that differs.
- **A confirm for many records follows /styles/confirm-dialog#many**: name up to 3, then
  a count and a total, and a check box from 10. The helpers are `names_or_count/2` and
  `confirm_check/2` in `Web.Components.Messages`.
- Phoenix hazards that are easy to trip on:
  - HEEx interpolates with `{…}` in attributes and bodies, and `<%= … %>` only for block
    constructs (`if`, `case`, `for`). Class lists use `[…]`. There is no `else if`; use
    `cond`.
  - Forms are `<.form for={@form} id="…">` built from `to_form/2`, with
    `<.input field={@form[:x]}>`. Never pass a changeset to a template.
  - Preload associations a template will read. Never cast fields set in code (`team_id`,
    `member_id`); put them on the struct.
  - Never call `String.to_atom/1` on user input.

## Suppressions

Every checker has an inline escape hatch. Use it rather than the central config.

- **Suppress at the narrowest scope that works, and say why there.** The suppression goes
  in the file that provoked it, with a short reason — not into `.credo.exs`. A
  suppression in a config file is a decision nobody reading the code will see.
- **Central config is only for what recurs across files.** When you are about to write the
  same suppression into a second file, move it to the config and delete the first one.
- **"False positive" is not a reason.** Say what the thing is: whose API, which D4H field,
  why the function is long.
- **Never suppress to make a check pass.** If you have not confirmed the code is correct,
  the check has done its job.

| Checker      | Inline form                                                                    |
| ------------ | ------------------------------------------------------------------------------ |
| Credo        | `# credo:disable-for-next-line Credo.Check.<Name>`, or `disable-for-this-file` |
| rumdl        | `<!-- rumdl-disable-next-line MD0xx -->`                                       |

## Guidance & standards

Project-specific architecture lives in [docs/](docs/README.md). Before a non-trivial
change, read the relevant doc:

- **Layers, and where new code goes** → [docs/README.md](docs/README.md).
- **How D4H data reaches the database, and what never gets deleted** →
  [docs/d4h-sync.md](docs/d4h-sync.md).
- **Member, activity, and equipment item history** →
  [docs/change-history.md](docs/change-history.md).
- **Teams without D4H** → [docs/records.md](docs/records.md).
- **Group qualification rules** → [docs/group-rules.md](docs/group-rules.md).
- **Every external service and its credentials** →
  [docs/external-services.md](docs/external-services.md).
- **Servers, deploys, migrations, and changing production data** →
  [docs/deployment.md](docs/deployment.md).
- **Background jobs: job or inline, retries, queues** → [docs/jobs.md](docs/jobs.md).
- **What is tested and why** → [docs/testing-strategy.md](docs/testing-strategy.md).
- **New routes and URL rules** → [docs/urls.md](docs/urls.md).
- **Words in the UI, emails, and PDFs** → [docs/writing.md](docs/writing.md).
- **Mockups for an issue, and screenshots on a PR** → [docs/mockups.md](docs/mockups.md).
  Draw on real pages with redline and SAR Duty's adapter in `tools/mockups/`, marking
  what changed; never redraw a page by hand. Shown inline, never a Claude Artifact. Plain
  screenshots only when asked.

Recurring maintenance prompts for agents are in
[agent_prompts/](agent_prompts/README.md).

For general technique, prefer the upstream docs over bundled guides:

- [Phoenix](https://hexdocs.pm/phoenix), [Phoenix LiveView](https://hexdocs.pm/phoenix_live_view),
  and [Ecto](https://hexdocs.pm/ecto).
- [Elixir](https://hexdocs.pm/elixir) and [Oban](https://hexdocs.pm/oban).
- [D4H API access keys](https://help.d4h.com/article/377-obtaining-an-api-access-key).
