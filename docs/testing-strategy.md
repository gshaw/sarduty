# Testing strategy

What the suite covers, what it deliberately doesn't, and what to add next. The test for
whether a test should exist: would a regression be **silent** and **costly** — a wrong
number on a tax credit letter, the wrong people in a group, one team seeing another's
data?

## Principles

- **Test intent, not implementation.** Assert what a team manager would notice, not how
  the code gets there.
- **No tautologies.** A test that restates the code, or asserts a number only the code
  under test could have produced, proves nothing.
- **Pure functions first.** Logic worth testing lives in a function that takes values and
  returns values, with `now` passed in. Test it with `use ExUnit.Case, async: true`, no
  database. [BuildGroupRulePreview.plan/3](../lib/app/operation/build_group_rule_preview.ex)
  is the reference.
- **Edges over happy paths.** Year boundaries, expired awards, empty inputs, a member from
  another team.
- **Deterministic.** No network, no `DateTime.utc_now()` inside the logic, no order
  dependence. A page whose rules turn on the date, such as tax credit letters (a year's
  are early until January 1 and close on August 1), reads `Service.Clock.utc_now/0`, and its
  test sets the date with `App.Clock.freeze/1`. That reaches the LiveView and the jobs
  Oban runs inline in it, and the test stays async.

## What we deliberately do not test

- HEEx markup, layout, and styling.
- Ecto schemas round-tripping through the database, and session handling
  beyond what `accounts_test.exs` and `user_auth_test.exs` already cover.
- Third-party libraries: Oban scheduling, Swoosh delivery, Typst's output.
- Live D4H or Mapbox responses. **No test may call them.** Oban runs inline in tests, so
  enqueuing a refresh would hit the real API. A job inserted inside a transaction runs
  inside it in tests, not after the commit as in production
  ([jobs.md](jobs.md)).

## What is covered today

- Accounts and auth: `test/app/accounts_test.exs`, `test/web/user_auth_test.exs`, and the
  `user_*` LiveView tests — the generated suite, kept.
- Group rules: `test/app/operation/build_group_rule_preview_test.exs`, and applying
  them to D4H against a stub: `test/app/operation/apply_group_rule_changes_test.exs`.
- Tax credit letter hours: `test/app/operation/count_tax_credit_hours_test.exs` counts
  each row's own times, merges overlaps (primary wins), and picks the year in the team's
  time zone. The letter list and the letter count the same way
  (`test/app/view_model/tax_credit_letter_filter_view_model_test.exs`).
- Short D4H fetches, which the refresh must never treat as complete:
  `test/app/adapter/d4h/page_test.exs`.
- The refresh deleting rows D4H no longer has, and only the current team's:
  `test/app/operation/refresh_d4h_data/upsert_*_test.exs`. Attendance, which letter hours
  come from, is checked for both the sync's month and activity fetches.
- The sync every 10 minutes: what it fetches when lists move, and the deletes it finds
  (`test/app/operation/sync_d4h_changes_test.exs`,
  `test/app/worker/sync_team_changes_worker_test.exs`), and its Healthchecks pings
  (`finish_run_worker_test.exs`). Which teams the full refresh queues, and when it pages
  (`schedule_team_refreshes_worker_test.exs`).
- Change sets: `test/app/operation/apply_change_set_test.exs` fails when anything but the
  applier calls a D4H write function, and checks a row D4H changed first is skipped.
- Attendance at the door: the times a send uses (`build_attendance_times_test.exs`), the
  day a typed time lands on (`record_attendance_scan_test.exs`), and what a send plans
  (`send_attendance_to_d4h_test.exs`), never a second row for a member.
- Change history: what the refresh and the sync record, and SAR Duty's own writes not
  recorded twice (`test/app/operation/record_d4h_changes*_test.exs`).
- Replies (#444): what a reply sends, that it never adds a row and closes at the start
  (`reply_to_activity_test.exs`), that the member's latest tap wins over D4H's status
  (`apply_change_set_test.exs`), and when the refresh sets `replied_at`
  (`test/app/model/attendance_test.exs`). The counts line (`reply_test.exs`), and
  replying from an activity's page and the Dashboard against a stubbed D4H
  (`App.AttendanceStub`). The Members table's order, counts, and New
  (`activity_members_test.exs`, pure).
- Records edits: `SaveMember.plan/4` and `SaveActivity.plan/4` name only what changed,
  pure, and the form LiveView tests run each edit against a stubbed Records.
- Mileage round trips: `test/app/operation/build_mileage_report_test.exs`, pure, with
  distances worked out by hand. `activity_mileage_live_test.exs` checks against a stubbed
  Mapbox that each lookup is asked once and saved, and a changed address is asked again.
- The team dashboard (#205): which activity is NextUp and what Coming up holds
  (`test/app/view_data/team_dashboard_view_data_test.exs`), which "Needs attention" items
  show and in what order (`team_attention_test.exs`), and the year's stats and charts
  (`team_dashboard_charts_test.exs`), all pure.
- A member's own pages (#389, #406): qualification groups and activities by month
  (`member_records_test.exs`) and For you to do (`member_to_do_test.exs`), both pure,
  milestones (`test/app/model/milestone_test.exs`), on rows in the database, and the Add
  to calendar file
  (`test/service/calendar_test.exs`).
- Who reaches a team page (#406): `test/web/router_test.exs` lists every route a member
  reaches, and `test/web/team_scoping_test.exs` checks every other team route 404s for a
  member who is not a team admin.
- Team scoping: `test/web/team_scoping_test.exs` opens another team's record on every
  `/teams/:subdomain/…/:id` route and expects a 404. It fails when a new route of that
  shape is not in its list. `test/web/live/group_live_test.exs` does the same for the rule
  editor's events.
- AI writing ([ai-writing.md](ai-writing.md)): `App.AI.ReportJobTest` checks a request
  holds no member or record, `App.AI.ToolTest` that no tool answers with one or with a
  key outside its list, and `App.AI.ToolsTest` that nothing in AI writing writes or runs
  a query on the team's records.
- URLs: `test/web/router_test.exs` checks every top-level path against the list in
  [urls.md](urls.md), and that the URLs devices and shared links hold still route.
- Most LiveViews have one smoke test that the page renders or redirects.

## Fuzz tests

The report language is the one place where typed text, from a team admin or an agent,
becomes SQL, so it is fuzzed with [ex_fuzz](https://hex.pm/packages/ex_fuzz). A fuzzer
runs a test on generated inputs and keeps each input that reaches new code, so it finds
the cases nobody thought to write. Each test's rule: any text runs, or gives a report
error. A crash, or SQL that Postgres refuses, fails it.

- `parser_fuzz_test.exs`: any bytes through `App.Report.Parser`. Its first run found
  two crashes: text that isn't UTF-8, and a number of 35 digits (Decimal's cap is 34).
- `report_words_fuzz_test.exs`: the built-in reports with whole words, values, and lines
  swapped from Coast Range SAR's catalog, so most inputs reach the compiler and the SQL.

`mix test` only replays each test's seeds and the failing inputs saved in
`test/fixtures/fuzz/`, in milliseconds. Fuzzing is by hand, never in CI: run
`mise run fuzz` (5 minutes a test; `MINUTES=10 mise run fuzz` for longer) after changing
the lexer, parser, compiler, or catalog. A failure saves its input to
`test/fixtures/fuzz/`; commit it with the fix, and it replays from then on. Coast Range SAR
is seeded from a fixed date in tests (`App.SampleRepo.now/0`), so a failure that depends
on `THIS_MONTH` or `LAST_N_DAYS` replays on the same rows.

## Random-case tests

Tax credit hours are money on a letter, and both of their bugs were cases nobody wrote
a test for: a start on December 31 after 4 pm (#29), and rows that begin at the same
moment (#584). So `count_tax_credit_hours_test.exs` also checks `count/4` against
[StreamData](https://hex.pm/packages/stream_data)'s made-up rows, 100 sets a property on
every run, beside the fixed cases for both bugs. The answer comes from a second, slower
count: mark every minute a row covers, primary over secondary, and count the marks. Rows
with logged time or no finish add their own minutes on top. Starts fall near each year's
first minute and both clock changes. A failure prints the smallest rows that fail.

Only tax credit hours have one. Another rule gets one when a bug shows it needs it.

## High-value targets

| Target                                           | Why                                           | Shape                           |
| ------------------------------------------------ | --------------------------------------------- | ------------------------------- |
| D4H struct `build/1` and `App.Adapter.D4H.Parse` | A D4H format change corrupts the copy quietly | Pure, against recorded D4H JSON |

## Known gaps

- **No recorded D4H JSON.** Every D4H request in tests goes to `Req.Test`, and the
  writes, the sync, and Records edits have tests against it. The stubs' JSON is written
  by hand, so the `build/1` functions still need responses recorded from D4H (#33).
- **Fixtures must come from D4H**, not be invented, when they stand for D4H's format —
  otherwise the test only proves the code agrees with itself.
