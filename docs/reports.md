# Reports

Reports (#768) are saved queries in a small language, run on one team's records. The
language is Google Sheets' QUERY language plus four pieces of Salesforce's SOQL: `from`,
dotted fields to a parent record, date ranges such as `LAST_N_DAYS:365`, and `:name`
values. `App.Report.run/4` is the way in, and `App.Report.run_sample/3` runs a query on
[Coast Range SAR](#coast-range-sar), the made-up team.

```sql
select member, sum(hours)
from attendance
where status = 'Attended' and year(activity.started_at) = :year
  and member.counted = true
group by member
pivot activity.kind
order by member.name
totals
```

## How to write a report

`/agents/reports` is the language for people, and `/agents/reports.md` the same
text for agents (#803). No login. `App.Report.Language` builds it from the parser's
clauses, functions, and ranges, the catalog's subjects and fields, and the compiler's
limits. A new clause, function, range, subject, or field argument fails
`App.Report.LanguageTest` until it has an entry there, and the test checks every
example on the page. A field says it's for team admins from its `shown`; a choice lists its values only when they're the same for every team. The
editor links to it as How to write a report.

## How a query runs

1. `App.Report.Parser` reads the text into an `App.Report.Query`. It knows no fields.
   It reads a form's arithmetic too, which the compiler refuses
   ([documents.md](documents.md#arithmetic)), and a day written `2026-04-15`, the same
   as `date '2026-04-15'`.
2. `App.Report.Compiler` checks every name against `App.Report.Catalog` before anything
   runs, and writes SQL. A mistake names its line and the closest field.
3. `App.Report.Runner` runs the SQL, reads the rows back by type, and makes the pivot's
   columns and the total row in Elixir.

The SQL reads each subject's `source`, an Ecto query already scoped to the team, as a
subquery, and joins the sources of the parents the query names. Names in the SQL come
only from the catalog; every value a query writes is a parameter. A query never reaches
a table the catalog doesn't name, so there is no `team_id` for it to forget.

A source selects only the columns the query reads. When a column needs a join of its
own, such as `attended_count` adding up the team's attendance, the source is an
`App.Report.Source` that says which columns need which join, and the join comes only with
them (#784). Before this, every page added up every activity's attendance for each of
its nine queries, and Activities took 274 ms where the old page took 10. Attendance's
`km` joins the row's trip on Travel the same way (#950).

## The catalog is an allowlist

The fields leave out emergency contacts, letter text, and keys: `select emergency_contact
from members` answers "Reports leave out emergency contacts." A member's `email`,
`mobile`, and `address` are team admins' fields, as the member's page shows them, and an
activity's `address` and `place` are everyone's who reads activities (#827). The rule
that left them out protected agents' answers, and agents no longer read records (#816).
`phone` and `coordinate` answer "Use mobile." and "Use place." A `place` compares only
with `is null`; its cell opens the viewer's maps app, and Download CSV writes it as
Latitude and Longitude columns.

**A field is a rule's existing home, never a copy.** `status` is
`Attendance.status_word_dynamic/1`, `standing` is `Standing.dynamic/1`, `counted` is
`Member.counted_dynamic/0`, `hours_tag_count` is `Activity.hours_tag_count_dynamic/1`,
and `not_seen(days)` is `Member.not_seen_query/4`. A rule that has only a pure function
gets an SQL twin on its model, with a test that the two agree, before a field reads it.

`years_on_team` and `months_on_team` (#1186) count whole anniversaries in the team's zone
from `joined_at` to `left_at`, or to today for a member `Member.current_query/2` keeps, so
a report charts retention without arithmetic, which reports leave to forms. Away time
counts, unlike Milestones' years, and a rejoined member counts from the first
`joined_at`, which D4H keeps when it reopens their record.

`milestones` (#1187) is `Milestone.query/3`, the SQL the Milestones page, the member
sidebar, and Your membership read: one row for each milestone a current member reached,
with its `kind`, `count`, text, `reached` day, and the `activity` that reached it. Its
source is that SQL as it is (`{:sql, {sql, params}}`), since its CTEs and local days are
no Ecto query. `reached_in(period)` takes the same periods as `on_team`. A row's hours,
in milestones and in reports' `hours`, `attended_hours`, and `attended_minutes`, are its
own start to finish, else D4H's duration: `Attendance.minutes_dynamic/0`, the twin of
`MemberRecords.minutes/1`.

A subject can be a rule's own answer instead. `tax_credit_hours` is
`CountTaxCreditHours.by_year/3` (#918), the count the letters print: time on one timeline
counts once and primary wins, which an SQL twin would copy line by line. Its source counts
in Elixir and hands the rows to SQL as one JSON parameter read with `json_each`, so a
query filters, groups, and joins `member` as with any subject. It counts every year on
each compile, about 240 ms on South Fraser's 37,000 attendances, outside the 2-second
limit, which only times SQL.

`team` and `organization` are one row each (#918): the team, and what its letters print
about it, and its organization, or none. They never read a logo, which only a letter
prints.

`checks`, `check_lines`, and `problems` (#1241) are one row for each check, each line of
one, and each problem a check found. A check's `checklist` and a line's text are as they
were saved, so a renamed or deleted checklist changes nothing. `problem_count` is
`Check.answer_counts_query/1`, the twin of `Check.problem_count/1`, and `readings` is
`Check.readings_dynamic/0`. Headings are no row. `days_open` counts the team's calendar
days. The line over their rows counts them in their own words, "8 checks", for any report
that doesn't group (`counts_rows?` on the subject), where other subjects count by the
first column.

A field with a `query` is a rule's own query of ids (#784): it's true for the rows the
rule keeps, `id IN (that query)`, so a rule that's already a query needs no twin.
`recent` is `Activity.finished_recently/3`, and `on_team(period)` is
`Member.on_team_query/4`. A field's arguments are a number of days, a period (`'all'`, a
year, or `'90d'`), a tag's title, or a group's title; a period, a tag, or a group can be a picked value, as in
`activity_count(:when, :tag)`, and its menu lists All, then the choices. A picked group
is its id, as Members' Group filter has always linked (`in_group(:group)`).

Adding a field:

1. Select its column in the subject's `source`, from the rule's home. A column that
   reads a join names it in the source's `needs`.
2. Add a `%Field{}` with a label and a type. `App.ReportTest` fails on a field without
   them, and runs every field alone, which fails on a join missing from `needs`.
3. A field that holds one of a few values is a `:choice` with the glossary's words as
   labels (docs/writing.md): a query compares by the label or the value, and a cell shows
   the label.

## Custom fields

A team's D4H custom fields are fields too (#840), written by title in backticks:
`` `Primary Cause` ``, or `` activity.`Task Type` `` from a parent. Sheets' QUERY quotes a
name with spaces the same way. The lexer keeps a backticked title as one word, and
`Catalog.field/3` finds it among the team's fields, so `shown`, menus, search, sorts,
and Did you mean work as for SAR Duty's own. A title matches in any case.

`App.Report.CustomFields` reads the team's definitions once per `Context`. A report
reads what a record's Fields tab shows ([custom-fields.md](custom-fields.md#where-they-show)):

- **Activities:** every live field of every kind. One title on two kinds is one field,
  read from whichever the activity's kind has; if their types differ it reads as text.
  Two fields with one title on one kind can't be told apart, so naming them fails.
- **Members:** only the fields the team copies, never a RESTRICTED one. Naming one it
  doesn't copy says so, and where to pick it.
- **Equipment:** every live field.
- RESTRICTED activity fields, and every member and item field, are for team admins
  only. Archived fields aren't fields. Records teams read theirs the same way (#1003).

The SQL reads `custom_values` with `json_extract`, and a source selects `custom_values`
only when a query names a custom field. Field ids come from the copy of D4H's
definitions, never from a query, so they're written inline; option labels are
parameters. A choice is a CASE from option id to label, a multiple choice a JSON list
of labels (so `includes` and `excludes` work as for tags), and a number is the number
D4H's text holds, or blank, never 0, for one like N/A.

Teams keep some counts and ids in text fields, as BCSARA's How many people received
assistance from SAR? and Agency File # are. `number(text)` reads such a field the way a
number field reads, and `digits(text)` keeps only the digits, so PROS#2025-123456 and
2025-123456 count as one police file (#363). Neither guesses: 999 for unknown is a
number, and a team leaves it out with its own `where`.

## How a column looks

Each field draws its own cell (#804): a date as a date, an activity's kind as its
coloured square, a record as a link to its page. `format started_at as month` picks
another look, from `App.Report.Formats`: a date as `date_long`, `date_time`, `month`,
`time`, or `days_ago`, hours as `hours` (212.5), a record or a kind as `text`, and a
member as `card`, a link to their ID card tab rather than their page. Other
types show one way, and the compiler says so. Money, such as an item's `cost_per_km`,
shows as dollars and cents (`Service.Format.money/1`, $0.67): D4H keeps it in whole
cents, and the source divides by 100 (#950). The format rides on the result's column,
and `<.report_table>` draws by it; Download CSV keeps the values as they are, a date as
its day, and only `date_time` adds the time: 2026-12-14 18:12 on the team's clock
(#1241). A chart will be a format for a whole report.

A check's `checked_at` and a problem's `opened_at` open the check, in any format, while
the team has Checklists on (#1241). Their cell is `:check`, which has the compiler select
the check's and its item's ids as two hidden columns, kept apart in the result's `checks`
so a row still has one value a column. A report that groups has no one check to open.

A `photo` (#1177) is a member's accepted ID card photo, through
`/teams/:subdomain/members/:id/image`, the path `Web.MemberPhoto` gives with when SAR Duty
last changed it, so a page of 85 members asks the team's records once an hour. A photo
waiting for a team admin is none. Its cell is a thumbnail that opens the member's ID card
tab, as `format name as card` does, and Download CSV writes the photo's link, or a blank
for none. It shows with ID cards or Member photos on, as `has_photo` does, and compares
with nothing: `has_photo` keeps the rows.

## The page's clauses

Clauses after the query draw the page around its rows (#784): a search box, tiles with
counts, filter menus, sortable headers, and pages. `App.Report.page/4` runs a report
this way; `App.Report.run/4` keeps every row the picks keep, for Download CSV.

```sql
select title, started_at, attended_count
from activities
order by started_at desc
search title, ref_id, tags
switch activity 'Kind'
  option incident 'Incidents' where kind = 'incident'
  option exercise 'Exercises' where kind = 'exercise'
filter when 'When' default soon
  option soon 'Up to 2 weeks ahead' where started_at <= NEXT_N_DAYS:14 sort date desc
  option upcoming 'Upcoming' where finished_at >= TODAY sort date
  option past 'Past' where finished_at < TODAY sort date desc
  each year(started_at) where year(started_at) = :when
filter status 'Status' more
  option draft 'Draft' where published = false
sort date 'Date' started_at
page 50
```

- `search` ORs `contains :q` over its fields. A list field matches on any of its titles.
- `switch` is the tiles, All first. Each counts its rows with every other pick on and the
  search off, all in one query; a query that groups counts each tile's groups on its own.
- `filter` is a menu, All first. `required` drops All, `default` picks where it starts (a
  value, or `THIS_YEAR`), and `more` puts it behind More filters. A filter with neither
  options nor `each` shows the menu of the value its name gives a field: `filter when
'Period'` with `on_team(:when)` lists All, the last 30 to 365 days, and the years. A
  period's menu has no All (see [A period](#a-period)).
- `option` is a value for the URL, a label, the `where` it adds, and the sort it picks,
  if any. `each` makes an option for each value of a field: each year, a choice's
  values, a list's titles, or an activity by its id, such as attendance's `activity`:
  its label adds its day, newest first, and `activity = :activity` compares ids, never
  titles, which repeat. A member is by their id too, by name (#1187), as Milestones'
  Member filter lists them, and so is an item (#1241), as two trucks can share a title. The parts of the query's `where` and the `each`'s that read no
  picked value narrow a menu of activities or of a field's values, so
  `where activity.kind = 'Incident'` lists only incidents; a choice's values, Yes and No,
  and this year are always listed. A required filter with an `each` starts on its menu's
  first choice.
- `sort` is a column header: its label, or its first field, names the column. `date` in
  the URL sorts as written, `date-` the other way.
- `page` shows that many rows at a time, and sorts by `id` last so no row lands on two.

A pick is a `:name` value, like `:year`, and rides in the URL by name, so the `reports`
table keeps no more than it did. A pick can name several options, as the attendance
check's link to Members does with `standing=active,away`: their `where`s are ORed, and
the menu says "Active or away". A switch's pick with no tile shows as a menu in the bar.
A value no menu has starts the control where it starts, its default or All. `App.Report.Picks` turns the picks into a plain query,
so the catalog checks every name and the limits hold. Before anything runs, every
option, each, search, and sort is checked as the query's own is, and a mistake names its
part: `Line 5, option draft: activities has no field publshed.` A filter whose value the
query reads, as in `where year(started_at) = :year`, must be `required`, unless the value
is a period. A report with
`pivot` has no tiles, pages, or sorts.

`<.report_page>` draws them on a report's page and in the editor's preview, from the
same `App.Report.View`. On the page, each pick is a link or a menu that patches the URL,
and the URL leaves out what a control starts on; a team's own report starts on the picks
saved with it. In the editor, a tile, a menu, or a header changes the preview, and Save
keeps the picks as the report's values.

## Charts

A report's last clause can draw its rows (#826): `chart stat`, `columns`, `lines`, `bars`,
`calendar`, `week`, or `map`, then `compare year`, `cumulative`, or `fill`. `App.Report.Chart` shapes the
rows the report already shows into what `Web.Components.Chart` draws, so a chart report
looks like the Dashboard's, and `<.report_chart>` draws it between the filters and the
rows. It adds no field and reads nothing the table doesn't.

- **The axis** is the first column, or the first two when they're `year()` and
  `month()`. A time axis gets every bucket the `where` allows, 0 for none:
  `field = RANGE`, `field <= NOW`, `months_since(field) < n`, and `year(field) = n`
  bound it, with a filter's pick added as its `where`. Any other axis draws the values
  the rows have, in their order. `chart columns fill` over whole numbers, such as
  `years_on_team`, draws every number from the lowest to the highest instead, 0 for none
  (#1186), and an empty value has no place on it. The rows and Download CSV keep what the
  query returns.
- **Series** are the pivot's columns, or the number columns after the axis. A pivot on
  kind keeps the kinds' colours; others take primary, then `--series-1` to `--series-5`.
- **A stat's number is the query's own total**, run once more without its axis, so a
  distinct count isn't the sum of its months.
- **`compare year`** runs the query again with `Context.year_back/1`: ranges, `NOW`,
  `days_since`, `months_since`, and each year value a year back. Fields' rules, such as
  Attended and Not retired, stay as of now, as the Dashboard counts.
- **Limits**: 60 columns, 60 points on a line or a stat's line, 366 calendar days, and 6
  series. Past one, the chart draws the first in axis order, as bars draw their first 15
  rows, with a hint under it: "The first 60 columns. The table has them all." The rows
  and Download CSV keep every row.
- **`chart map`** takes a row's activity and its `place` (#827) and draws the
  Dashboard's map by its rules (`TeamDashboardCharts.map_points/3`): nothing over 150 km
  from the team's base, kind colours, and large dots for `LAST_N_DAYS:30`. At most 500
  dots.
- The chart reads every row the picks keep, not one page; Download CSV leaves it out.

## Show as photos

`show as photos` (#1177) is the last clause in place of a chart, read into the same
`chart` slot with the kind `:photos`, so the chart's checks and its place on the page
come with it. It needs a `photo` column. `<.report_photos>` draws the page's rows, not
every row, as a grid in place of the table: each photo a link to the member's ID card
tab, with the row's other columns as the words under it. A member with no photo shows
the ID card's oval, dashed, so the gaps show before cards are printed. The built-in
Member photos is every current, counted member, A to Z.

## Lists drawn by a report

Activities, Members, and Milestones (#1187) are drawn by their reports (#784): `App.Report.Lists` holds each
list's text, and the page runs it with `App.Report.page/5`. The tiles, the search, the filters, the sorts,
and the pages come from the clauses; the cells, Add activity, and Save as report stay in
the page's code, which passes its own table to `<.report_page>`. A filter's name is the
URL param the page always used, so Home's links still open the same list. Members' Period,
Group, and Tag are filters without options: each shows the menu of the value it gives
`on_team(:when)`, `in_group(:group)`, and `activity_count(:when, :activity_tag)`. Home's
attendance check counts Members with `App.Report.ids/4` on its link's params, so the
count and the list agree.

Save as report opens New report on the list's text, with the picks as its values and in
its name: `/reports/new?list=activities&activity=exercise`. Members and Milestones have it too. A copy draws plain report
cells, not the list's own. Lists are not on the Reports page.

A field can say which teams, and which viewers, may read it (`shown` in
`App.Report.Field`). To one that may not, it's no field, and an option, sort, or search
that reads it drops out of the page. A
choice can hide some of its values from a viewer too (`hidden_choices`), and an option
that compares with one drops out. The text has no rule of its own for who sees what.

A page runs as a team admin unless it's given `team_admin?: false`, for a member
(decision 4 of #784). A member can't read Details missing, Not seen, Holds
items, or D4H access, so those filters go. Their `standing` is `Standing.visible/2`'s:
someone away is Active, so they get the Active tile, and its count can't give away who
is away. Reports themselves are only for team admins.

`App.Report.ids/4` gives the ids of every row the picks keep without reading the
fields the list shows, so a count elsewhere can agree with the list it links to.

## Dates and time zones

SQLite has no time zones. `App.Report.LocalTime` writes a stored UTC time as the team's
local time with a CASE over the zone's periods from tzdata, so `year()`, `month()`, and
`days_since()` follow daylight saving time. Ranges (`TODAY`, `THIS_YEAR`,
`LAST_N_DAYS:n`) and `date '2026-01-01'` become UTC bounds in `App.Report.Range`.

A year compared with one, as in `year(started_at) = :when`, is a range too: the stored
time between two UTC bounds, not each row's local year worked out first. It keeps the
same rows and reads 3,559 activities in a quarter of the time (#784).

`LAST_N_DAYS:n` is today and the n days before it, whole days in the team's time zone:
`Service.DayRange.last/3`, the app's one rule for "the last n days" (#784). Activities'
Last 30 days, Members' Period, and the attendance check mean the same.

`NEXT_N_DAYS:n` is today and the n days after it, and `<=` adds everything before them.
Activities opens on Up to 2 weeks ahead, `started_at <= NEXT_N_DAYS:14`.

### A period

A value compared with a date using `=`, as in `started_at = :when`, is a period
(#1137): Members' period value (`Service.Period`) plus the last n months and two days,
`2025-12-01..2026-11-30`, both included. Never `all`. `<`, `>`, and `!=` still take one
date. Every form becomes a first and last day when the report runs, in the team's time
zone, so a relative pick moves with the calendar: the last n months are whole months,
this one included, as Chores counts them.

`filter when 'Period' default '12mo'` is its picker. It needs no `required`, starts on
this year without a `default`, and a `default` that isn't a period is a mistake on its
line. Without a `filter` line the picker is one of the report's values, named after it.
The menu is Pick dates…, the last 30 and 90 days and 12 months, then every year from this
year, or the newest activity's when later, back to the first. A pick or `default` the menu
lacks joins its kind. Over 12 choices the menu is a combobox. Pick dates…'s value is the
dates on screen, so picking it freezes them; From and To then follow the menu, named
`values[_dates][when][from]`, and `ReportTable.fold_dates/1` turns them back into one
`when` before the URL changes. A pick that isn't a period runs the filter's `default`, on
the page and in Download CSV alike, since `App.Report.Picks` checks it before either.

The line over the rows ends with the days it ran over, "3 rows, Dec 1, 2025 to Nov 30,
2026" (`View.period`), unless the report has two periods. `compare year` moves a year or
dates back a year, and counts the last n days from a year ago.

A saved report's picks are where it starts, so `App.Report.start_on/2` keeps any other
pick in the URL, even the query's own `default`: a report saved on its AGM dates with
`default '12mo'` keeps `when=12mo` in its sort links and Download CSV.

A D4H date field holds a day, not a moment. `LocalTime.day_start/2` reads it as the
start of that day in the team's zone, with that midnight's own offset, so Jan 1 never
slips back to Dec 31. A date and time field is a moment, as `started_at` is.

## Built-in and saved reports

Built-in reports live in `App.Report.BuiltIn`, change with the app, and can be copied
but not changed; a test opens every one. A team's own reports are rows in `reports`
(`App.Model.SavedReport`): the query and its picked values, never the rows. The query
is checked again on every run, so a field that goes fails with a message on the
report's page. `App.ViewData.Reports` treats both the same, by `id` in the URL: a team's
own report by its row's id, a number, and a built-in one by its slug, never a number.
Every team sees every built-in, since Records serves custom fields as D4H does (#1003),
except one marked `needs:`, which only a team with that feature on lists or opens
(`BuiltIn.runs?/2`): `:id_cards` for Members without a photo (#1012),
`:member_photos` for Members with a photo waiting (#1028), `:photos`, either one, for
Member photos (#1177), and `:checklists` for Checks done, Check log, and Check problems
(#1241).

## Limits

5,000 rows, 12 pivot columns, and 2 seconds. A page shows at most 500 rows, and a report
with `page` has no 5,000-row limit, since each page reads only its own. Download CSV has
every row (`max_rows: :infinity`, #1241), up to the query's own `limit`, so a year of
checks downloads whole. A run past 2 seconds is interrupted (the connection's timeout
interrupts SQLite) and says to narrow the report.

## Coast Range SAR

Coast Range SAR (CRSAR) is a made-up team, the same for every team (#816). An agent
writing a report runs it there with `App.Report.run_sample/3`, which returns the same
`%App.Report.Result{}` as `run/4`, so it catches a wrong answer, such as 0 rows or a
double count, before a team admin sees the report on their own team. It is also the cast
every mockup draws ([mockups.md](mockups.md)).

- **The cast** is `App.CoastRange.build/1`: plain structs, a pure function of `now`, with
  every date counted back from it. Names, ref ids, and 604-555-01xx numbers never change.
  `App.SampleRepoTest` fails when a field in the catalog has no value on the team, or a
  choice or a true or false never shows up, so a new field needs rows here too.
  `App.Operation.SeedCoastRange.call/3` inserts it into any repo.
- **Its own database**: `App.SampleRepo`, with App.Repo's migrations, in
  `sarduty_sample.db` beside the main database (`db/sarduty_sample_dev.db` in dev,
  `_test` in tests). It is migrated and seeded before the supervisor starts, as the main
  database is, and `ReseedSampleWorker` seeds it again every night so "last 30 days"
  always has rows. A reseed is one transaction, so a run reads the old rows or the new.
- **The engine takes its database from the context.** `App.Report.Context`'s `repo` is
  where every read goes: the context's own reads, the catalog's menus, and the runner.
  It is App.Repo unless `run_sample/3` sets App.SampleRepo. A test proves a sample run
  never reads App.Repo, and a team's run never reads App.SampleRepo.

Decided 2026-11-02:

- **A file, not `:memory:`.** A run past 2 seconds ends with DBConnection disconnecting
  its connection, and exqlite closes the database. An in-memory database closes with it,
  and the next connection opens an empty one. A file keeps its rows. `:memory:` also
  means one connection, so every agent's run would wait on the one before; a shared-cache
  URI needs a connection held open forever, and its table locks fail at once with
  `SQLITE_LOCKED` rather than waiting. The file is about 1 MB, two connections, and its
  pages in the OS cache: nothing to count against the machine's memory.
- **On the volume, not `/tmp`.** Fly resets the root file system at every boot, so `/tmp`
  would run all 127 migrations on each deploy (about 1 s on a laptop). On the volume, a
  deploy runs only the new ones, and seeding takes about 150 ms.
- **No sandbox in tests.** Tests only read it, async, without checking out a connection.
  The one test that reseeds it is not async, so it never runs beside them.
- **Migrated on one connection**, as the main database is (App.Application), so no
  migration is prepared against a schema another connection has stale. A failure is
  logged and the site starts without it; `run_sample/3` then says it isn't ready.
