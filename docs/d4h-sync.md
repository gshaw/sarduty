# D4H sync

D4H is the system of record. SAR Duty keeps a local copy so pages load without an API
round trip, and so it can compute things D4H can't (letter hours, group rules). This doc
covers how the copy is refreshed and where it drifts from D4H.

## When it runs

Two runs keep the copy fresh: a sync of what changed, every 10 minutes, and a full
refresh once a night as the safety net (#163).

### The sync every 10 minutes

- Oban cron runs [ScheduleTeamSyncsWorker](../lib/app/worker/schedule_team_syncs_worker.ex)
  every 10 minutes. It enqueues one
  [SyncTeamChangesWorker](../lib/app/worker/sync_team_changes_worker.ex) per team with a
  key, on the `sync` queue, so it never waits behind another team's full refresh. Oban's
  `unique` keeps it to one job per team, and a team whose full refresh is running is
  skipped. So is a team whose key D4H rejected (`d4h_sync_state["key_rejected"]`): its
  first 401 or 403 stops the syncs until a new key is saved in team settings or a nightly
  refresh gets past the key.
- Opening the team dashboard queues one too, when the last sync is over 2 minutes old.
- [SyncD4HChanges](../lib/app/operation/sync_d4h_changes.ex) asks each of the 18 lists for
  one row sorted by `updatedAt`, 4 at a time. That gives each list's total and newest
  change. If none moved since the last look (`teams.d4h_sync_state`), only the open
  years' read below follows: 16 small requests and 3 pages, and one
  more each on a team with safety reports on and one with On call on.
- Every sync reads the open years' activities whole (#358): this year's, and last
  year's too from January to April ([Service.Period](../lib/service/period.ex)). D4H
  doesn't change an activity's `updatedAt` when its tags change, so the heads never see a
  tag edit, and letters and "Needs attention" read those tags. One page per kind with
  `starts_after`; only rows that differ are written. Tag titles come from the local copy.
  SAR Duty Records changes `updatedAt` with tags, so the heads already see its edits, but
  it takes the same read so both services stay on one path.
- A small list that moved (members, qualifications, awards, award certificates, groups,
  memberships, equipment items and usages, whiteboard notes, location bookmarks, safety
  reports, off call times) is fetched whole through the full refresh's own stage, along
  with the lists that point at it, so rows skipped for an unknown parent come in. Their
  stale-row deletes and the member departure rule keep working. Equipment usages and
  safety reports come after activities, so a new activity's are linked to it.
- Activities that moved are fetched with `updated_after`. Then every id D4H lists for
  that kind, one or two pages, is compared with this copy to mark deletes (#160), as the
  full refresh does. D4H's `deleted=true` list would be cheaper, but it comes back empty
  for the team's service-account key (tested 2026-10-07). A tag change refetches every
  activity, since activities store tag titles.
- Attendance has no `updated_after`, so it pages by `updatedAt` descending until rows are
  older than the cursor. Then each activity touched by either step has its attendance
  fetched whole, and local rows D4H didn't return are deleted.
- When the attendance totals still differ, counts by year and then by month find a
  window, and that month is fetched again with its stale rows deleted. This finds deletes
  on activities nothing else touched. At most one month per sync, and it's logged: rows
  D4H has but this copy skips keep the counts apart.
- The cursor is the newest `updatedAt` D4H showed last time, less 5 minutes, so the
  server's clock never matters.
- Nothing changed means no broadcast. A change sends `{:team_refreshed, team}`
  (`Team.refreshed/1`) and `{:synced, lists}` with the lists that changed on the team's
  topic (`Team.topic/1`), where an open activity page, the Activities list, and the
  Calendar reload when they can touch them, and the Dashboard and Group review reload (#1183). Adminland, which follows every team,
  hears `{:team_refreshed, team}` on the global `team_refresh` topic too. It also queues
  pass updates. Syncs never write `d4h_refresh_result`; they set `teams.d4h_synced_at`,
  and the dashboards say "Updated from D4H 4 min ago".
- SAR Duty's own changes go on the same topic: `{:activity_changed, id}` from each
  operation that changes an activity, and `:to_do_changed` from a chore, certificate,
  safety report, or member photo (`Team.to_do_changed/1`). The Dashboard reloads its top
  half on either, at most once a second, and its year's charts only after a sync. The
  Activities list reloads on any activity's change, at most once a second, with the
  filters and page it has open, and so does the Calendar, on its month and kind (#1237).
- A failed sync isn't retried, since the next is 10 minutes away. Honeybadger hears about
  it once, after an hour of failures. A missing or rejected key is left for the nightly
  refresh to report.
- Each round pings `HEALTHCHECKS_SYNC_URL` once: see [Monitoring](#monitoring).

### The full refresh every night

- Each team on D4H comes due at 06:00 UTC. Oban cron runs
  [ScheduleTeamRefreshesWorker](../lib/app/worker/schedule_team_refreshes_worker.ex)
  every 10 minutes (`config/config.exs`). It enqueues one
  [RefreshTeamDataWorker](../lib/app/worker/refresh_team_data_worker.ex) for each team
  not refreshed since (`teams.d4h_refreshed_at`), unless one is already waiting to retry.
  So a refresh that crashed, ran out of attempts, or was skipped by a deploy over 06:00
  runs again within 10 minutes, not the next day. Nothing carries over between runs.
- The team dashboard's refresh button and the admin dashboard enqueue the same jobs.
- The `refresh` queue has a limit of 1, so one team refreshes at a time. A failed job
  retries after 15 minutes, then 30 (`max_attempts: 3`). If all three fail, the next
  run queues it again, so a failing team is tried about once an hour until it works.
- It records the list heads it saw before its first stage, so the next sync picks up
  whatever changed while it ran. At the end it counts what the syncs missed, by table,
  in its `d4h_team_refresh` event: the rows it wrote, or for tags, custom fields, safety
  reports, whiteboard notes, location bookmarks, and off call times, whose stages write
  every row, the rows it added; and each table's deletes, as `<table>_deleted`. If that stays at zero
  for a month, run it weekly.
- [CheckRefreshMisses](../lib/app/operation/check_refresh_misses.ex) sends a Honeybadger
  notice when a night's count is over the table's normal: its highest over the team's
  last 30 nights, once it has 7. A few teams' refreshes rewrite thousands of rows every
  night (2026-12-13), so the normal is each team's own.
- Each run pings `HEALTHCHECKS_URL`: see [Monitoring](#monitoring). A failed team
  writes `Error: …` to `teams.d4h_refresh_result`, which both dashboards show. When the last attempt fails, the
  error goes to Honeybadger.
- A missing key, or one D4H rejects with 401 or 403, is not an app error. The job writes
  `Error: No D4H key…` or `Error: D4H rejected the team key (401)…` and cancels, so it is
  neither retried nor sent to Honeybadger. It tries again after the next 06:00.

### What changed

Both runs record what they change in the copy as `d4h_changes`, the history on member and
activity pages. A team's first refresh records nothing. See
[change-history.md](change-history.md).

When an attendance row's status moves to attending or absent before its activity starts,
both runs set `attendances.replied_at` to D4H's `updatedAt`: the member replied then
(#444). A move back to requested clears it. A new row, or a change after the start, the
door's, leaves it as it was (`Attendance.replied_at/4`).

## Monitoring

- **Healthchecks.** Healthchecks emails when a check is down or its ping is late.
  - `sarduty-sync` (`HEALTHCHECKS_SYNC_URL`): once per round. The scheduler pings
    `/start` and queues [FinishRunWorker](../lib/app/worker/finish_run_worker.ex), which
    waits until no team job is left and then pings success, or `/fail` when a team's sync
    crashed. Only jobs queued since the round started count. Period 10 minutes, grace 20
    minutes. A late ping means a round no longer fits in 10 minutes. A round was about
    1 s per team in October 2026.
  - `sarduty` (`HEALTHCHECKS_URL`), the full refresh: every run pings success, or `/fail`
    when a team is still due 2 hours after 06:00 UTC. A team cancelled for its key
    doesn't count. Period 10 minutes, grace 20 minutes. The check is down only while a
    team is behind, and comes back up within 10 minutes of its refresh. Until
    2026-11-13 it was one ping pair a night, and on 2026-11-12 a crashed finish job left
    it down 21 hours with every team refreshed. A full refresh was 26 s per team.
  - Oban's Lifeline puts a job left executing by a restart back after an hour, and its
    Pruner drops finished jobs after a week (`config/config.exs`).
- **D4H rate limits.** D4H sends no rate-limit headers. Every 429 is logged, recorded
  as a `d4h_rate_limited` event, and sent to Honeybadger as one grouped error
  (`d4h-429`), before Req's retry hides it. The first one is the cue to sync less often
  or fetch fewer pages at once.
- **Events, for looking back.** The `events` table ([Event](../lib/app/model/event.ex))
  records each sync round (`d4h_sync_round`: how long, how many teams, changed, failed,
  rejected keys, 429s), each team refresh attempt, and each team sync that changed
  something, failed, or found its key rejected. Quiet syncs record nothing.
  `/admin/events` shows the last round, how many teams have refreshed since 06:00, the
  last day's failures and 429s, and the events by kind and team. Events are kept 90 days. They don't alert; Healthchecks
  and Honeybadger do.

## Which key

Every D4H request uses the team's key (`teams.d4h_access_key`, an `EncryptedString` set
on team settings' Change access key page). Users have no D4H keys.

Each team should create the key from a D4H member named "SAR Duty" rather than a
person, so D4H history shows SAR Duty for changes made here and the key outlives the
people on the team. `teams.d4h_access_key_owner` holds the key's D4H member name, from
`whoami` when the key is saved and at the start of every refresh. Change access key and
`/admin` flag a key whose owner isn't a SAR Duty account. D4H doesn't say when a token
expires.

A key acts as the D4H member who made it: an Owner's key can do everything SAR Duty
does, an Editor's lacks a few rights (#727). The team's `/team/{id}/whoami` says which
in `context.permissions` (the account's `/whoami` has none), stored as
`teams.d4h_permissions` with `d4h_permissions_checked_at`, read by
[CheckTeamKey](../lib/app/operation/check_team_key.ex) when a key is saved, on Check
again, and at the start of every refresh. [D4HAccess](../lib/app/model/d4h_access.ex)
maps each thing SAR Duty does to the rights it needs; `Team.d4h_can?/2` asks it. Records
sends no permissions, so a Records team refuses nothing.

Access key never sends the saved key back to the page. A new key goes through
[SaveTeamKey](../lib/app/operation/save_team_key.ex), which asks D4H `whoami` and saves
it only if the key's member is on this team.

## The stages

[RefreshD4HData](../lib/app/operation/refresh_d4h_data.ex) runs these in order, in one
process, **without a transaction** — a failure halfway leaves the earlier stages written:

1. Team logo, saved to the file store ([files.md](files.md)), not the database. When the
   store can't answer, the refresh goes on and the next night's tries again.
   `teams.logo_at` moves only when the bytes change, and the logo's URL carries it
   (`Web.TeamController.logo_url/2`), so a new logo shows at once.
2. Members.
3. Tags, copied to `tags` for templates (#162), and kept in memory to turn activity tag
   references into titles. The sync saves the list each time it fetches it for
   activities. Each tag keeps its owner (`owner_type` "Team" or "Organisation", and
   `owner_id`): an organisation's tags are read-only to its teams (#289). Records sends
   a team owner; a missing owner stays nil.
4. Exercises, events, incidents → `activities`.
5. Attendance.
6. Qualifications, then qualification awards, then which awards have a certificate: the
   documents D4H attaches to an award, by id only (#314). The file stays in D4H, and
   SAR Duty fetches it when someone opens it. Records serves none yet. A team's list
   includes its organization's qualifications, kept as `organization_owned` (#652) and
   never renamed or deleted from SAR Duty, like its groups.
7. Groups, then group memberships.
8. Equipment items, then equipment usages ([equipment.md](equipment.md)). A team without
   D4H's equipment module gets a 403 and has none.
9. Whiteboard notes; see [Whiteboard](#whiteboard).
10. Safety reports, while the team has them on; see [Safety reports](#safety-reports).
11. Off call times, while the team has them on; see [Off call times](#off-call-times).
12. Location bookmarks; see [Location bookmarks](#location-bookmarks).

After the last stage, a team with Files on queues the copy of its D4H files; see
[Files from D4H](#files-from-d4h).

Order matters: attendance needs members and activities, awards need qualifications,
memberships need groups. A row whose parent is unknown locally is skipped.

Each stage does `get_by` then `update!` or `insert!` on the D4H id, rather than an
`on_conflict` upsert, because the real upsert does not set `updated_at`
([upsert_members.ex](../lib/app/operation/refresh_d4h_data/upsert_members.ex)).

Progress goes through [Progress](../lib/app/operation/refresh_d4h_data/progress.ex): each
update writes `teams.d4h_refresh_result` and broadcasts it with `Team.refreshed/1`, on
the team's topic and the global `"team_refresh"`. `Team.refresh_state/1` reads the column for both dashboards: `OK`, anything
starting `Error:` is a failure, and any other text is a stage in progress.

## Whiteboard

The team's whiteboard notes (#515), which everyone on the team reads on the Dashboard
and the Whiteboard page, are copied to `whiteboard_notes` by
[UpsertWhiteboardNotes](../lib/app/operation/refresh_d4h_data/upsert_whiteboard_notes.ex).

- The whiteboard is the sync's 14th list head. Post, Change, and an archive by hand move
  its `updatedAt`, and a delete lowers its total. When either moved, the sync reads every
  note, archived ones and the organization's too, and writes them in one transaction,
  keyed by D4H id so a note keeps its local id. Notes D4H no longer has go. The nightly
  refresh does the same read every night.
- A note that runs out on its day changes nothing in D4H and needs no sync: pages show
  `archived_at > now` from the copy.
- Every note is one page today: the largest team's 752 notes came back in one page of 1000 in under
  a second (2026-10-24).
- **A 403 is the module off, never a rejected key.** One D4H team of 15 had the module
  off (2026-10-20), and D4H answers 403 "The required modules are not enabled for this
  context". The head reads it as an empty list, and the read saves no notes and sets
  `teams.d4h_whiteboard` false, which hides the Dashboard's strip and the Whiteboard page.
  Any other 401 or 403 stops the team's syncs (`key_rejected`), so this one is rescued
  where it is asked. While it is off, the sync skips the whiteboard and the nightly
  refresh tries again, so a team that turns the module on gets its notes the next night.
- **A team turns the whiteboard on** in team settings' Features tab (2026-10-28),
  `teams.whiteboard_enabled`, off on a new team. Turning it on reads it at once. While it
  is off, neither the sync nor the nightly refresh asks D4H for it. Teams that had notes
  when the switch came in started with it on.
- SAR Duty Records serves the whiteboard in D4H's shape, always on.

## Safety reports

A team's D4H health and safety reports (#841), with its organization's categories and
severities, are copied to `safety_reports`, `safety_report_categories`, and
`safety_report_severities` by
[UpsertSafetyReports](../lib/app/operation/refresh_d4h_data/upsert_safety_reports.ex).
See [safety-reports.md](safety-reports.md).

- **Only while the team has them on** (`teams.safety_reports_enabled`, team settings'
  Features tab, off on a new team). Turning them on reads them at once. A SAR Duty
  Records team is asked the same way; Records' module is always on, so it never answers 403.
- The reports are the sync's 17th list head, asked only while the team has them on and
  D4H answers for them. A team that has neither has no head for them. A head that moved
  reads all three lists whole, with the reports' documents, and replaces the team's
  copy in one transaction, keyed by D4H id. Reports D4H no longer lists go. The nightly
  refresh does the same read.
- **A report's photos and PDFs stay in D4H.** The copy keeps only their list, on
  `safety_reports.documents`, as an award keeps its certificate's id; a file opens
  through SAR Duty, fetched from D4H each time. A document added in D4H moves no
  report's head, so it shows after the next moved head or the nightly refresh.
- **D4H doesn't move a report's `updatedAt` when only a field's value changes** (live
  test 8 on #841), so a value changed in D4H shows after the nightly refresh. Text
  changes, approval, adds, and deletes show within 10 minutes.
- **A 403 is the module off, never a rejected key.** It comes from any of the three
  lists. A 403 on the documents alone keeps each report's files as they were. The head reads it as a total of -1, which no list has, so a team with no
  reports still sees its head move. The read then saves nothing, keeps the reports
  copied, and sets `teams.d4h_safety_reports` false, which hides the pages. The sync
  stops asking, and the nightly refresh asks every night while the switch is on, so
  the pages come back the morning after the team turns the module on in D4H.

## Off call times

Off call times go both ways (#1267). SAR Duty keeps them in `member_off_call_times`, for every
team with [On call](members.md#off-call-time) on. A team that has on call in D4H, where
they are duties, gets a copy there, away periods included, and what someone changes in
D4H comes here. [MatchOffCall](../lib/app/operation/match_off_call.ex) does all of it, and
[Plan](../lib/app/operation/match_off_call/plan.ex), a pure function, decides.

- **When**: right after a change here, and at the end of every 10 minute sync, also when
  no list moved. That sends what a save could not, and the days of a weekly time as they
  come within 2 weeks. The save never waits for D4H to agree: with D4H down it is saved
  here, pages say "D4H does not have it yet." or "D4H still has this time.", and a later
  sync sends it.
- **It compares hours, never ids.** D4H joins times that touch and gives them new ids,
  answers with one duty or none, and can leave one with no length. So SAR Duty keeps what
  D4H had last time for each member, in `d4h_off_call_lists`, and compares three things
  one stretch at a time: the hours here, in D4H now, and in D4H last time. Only D4H
  changed: take it. Only here: send it. Both: the later change, whole.
- **What SAR Duty sent is not a change in D4H.** Its own writes since the last read are in
  `change_set_rows`, and `last_row_id` says which of them that read could hold. One that
  failed counts too, since D4H can make a change and never answer.
- **What goes**: the hours where D4H differs, from now on. Off call first, then on call
  time only over off call time that nothing here covers any more. Never the note or an
  away period's reason. Nothing for a member who is retired, not a person, or off call
  unless D4H says otherwise, and nothing while the key lacks any Duty right.
- **An away period always wins**: ended or shortened in D4H, it is put back.
- **A repeat made on D4H's website** is a row for each of its days, which share
  `d4h_repeat_id`, and only D4H changes them. D4H names the first day as their parent, and
  another day once the first is deleted, so the id is read each time and never compared
  with an old one. SAR Duty never sends on call time over one of its days.
- **A time removed here keeps a row** with `removed_at` until D4H has let go of the hours,
  so a change there can be told from an older one. No page reads it.
- **One lock, for one member** (`App.Lock`, `off_call:<member id>`), held while a save or a
  sync reads that member's list, saves, and sends. A sync takes them one at a time, only
  for members who differ, and reads each again under the lock, since its own read is
  older. Nothing takes a second lock while it holds one, so nobody waits in a circle, and
  a save waits for one member, never for a team's sync.
- **Two answers decide who gets a copy.** `teams.d4h_on_call` is D4H's: yes, no, or empty
  until it has said. `teams.on_call_enabled` is the team's switch on the Features tab, off
  on a new team, and it alone decides whether there is an On call page (`Team.on_call?/1`).
  Both together are `Team.on_call_in_d4h?/1`. Turning the switch on reads D4H's times
  first, sends nothing, and a read that fails leaves it off: without them the page says
  everyone is on call. The next sync sends the rest.
- **The full refresh asks D4H every night**, with the switch on or off, so a team that
  turns the module on in D4H gets its copy the next day. No answer keeps the last one, and
  the refresh goes on. After the module was off, a time missing from D4H is sent again,
  not deleted here. A SAR Duty Records team is never asked.
- **Only D4H's own words mean off**: a 403 with "The required modules are not enabled for
  this context". Any other 403 is a key without the right, and keeps the last answer.
  Neither stops the team's syncs. The whiteboard and safety reports take any 403 as off.
- **The read asks for what ends after now** (`after`), every page. Times that have ended
  stay here as they were.
- **They are the sync's 18th list head**, asked only for a team with a copy in D4H. The
  head has no date filter, since a time that ends would move a filtered total. One added or
  deleted moves this total, and a change moves `updatedAt`. The nightly refresh reads the
  list even when the head has not moved, since two changes in one second can leave it
  where it was.
- **Where a member starts**, on or off call, is on D4H's member, `members.starts_off_call`.

## Files from D4H

On a D4H team with Files on, each full refresh queues
[CopyD4HFilesWorker](../lib/app/worker/copy_d4h_files_worker.ex) once it finishes, and
[CopyD4HFiles](../lib/app/operation/copy_d4h_files.ex) copies the files D4H holds on
the team's events, exercises, incidents, equipment items, and equipment models into
Files, on the same record here (#1184 Part 4). The sync every 10 minutes never copies.

- **It only adds, once.** `d4h_file_copies` keeps each D4H document id copied, and
  outlives the file's row, so a file deleted or changed here is never copied again,
  and one changed in D4H isn't either. `record_files.d4h_document_id` marks a copy.
- **What a copy is.** D4H's title, with its extension when the title lacks it, is its
  name. Added is when D4H got it, and Added by the member D4H names, or "D4H" when the
  team has no such member. Team admins only unless D4H says `UNRESTRICTED`. It is kept
  as Add files keeps a file: a photo becomes JPEGs, a PDF stays as it came.
- **Main photos come with the documents.** D4H keeps an item's or a model's main photo
  as one of its documents (`profile`). Each type is listed with `profile=true` and
  `profile=false`, since D4H doesn't say what a list without it holds, and a document in
  both comes once. The copy never asks for an item's or a model's image.
- **What stays in D4H.** A file on a member, an award, a safety report, a repair, a
  folder, or the team; on a record SAR Duty doesn't have, an activity with logged time,
  or a deleted activity; and one over 100 MB, by D4H's listed size. Every type comes, and
  each is checked for viruses as a new file is (#1184 Part 2). A file SAR Duty can't read
  is recorded and never tried again.
- **In the background.** The job runs on the `files` queue, one file in memory at a
  time, and the refresh neither waits for it nor fails with it. A file that didn't
  download is tried again at the next full refresh. A team with Files off, or on SAR
  Duty Records, copies nothing; turning Files on copies at the next full refresh.

## Location bookmarks

The team's named places (#614), which name places in the activity form's Address list,
are copied to `location_bookmarks` by
[UpsertLocationBookmarks](../lib/app/operation/refresh_d4h_data/upsert_location_bookmarks.ex).

- The sync's 15th list head. Every read, the head's too, sends `exclude_org_data=true`:
  a team names its own places, and its organization's bookmarks are left out.
- When the head moved, the sync reads every bookmark and replaces the team's copy in
  one transaction, keyed by D4H id. Archived bookmarks and ones D4H no longer has go.
- D4H's API only reads bookmarks; a D4H team changes them in D4H. SAR Duty Records
  serves them in D4H's shape.

## Custom fields

D4H's custom fields (#681) are the sync's 16th list head: their definitions, copied to
`custom_fields`. Their values ride on activities, members, and equipment. SAR Duty
Records serves them in D4H's shape (#1003), and bumps a record's `updatedAt` when only
its values change, which D4H doesn't, so the heads see a value change on Records. See
[custom-fields.md](custom-fields.md).

The team's own field values (#1056 step 5) are on the team's record, which has no list
head, so the syncs never read them. The nightly refresh, General's Refresh, and SAR
Duty's own Change fields keep them; a value changed in D4H waits for one of those.

## Where the copy drifts

- **Up to 10 minutes behind** for anything D4H marks with a new `updatedAt`, and for
  adds and deletes, which move a list's total. A change that moves neither waits for
  the nightly refresh. A member's status change and permission change (Owner to Editor
  and back, in D4H's web app) both move the member's `updatedAt`, so losing manager
  access reaches SAR Duty within 10 minutes (tested 2026-10-06).

- **Attendance, qualifications, awards, groups, group memberships, tags, and equipment
  items and usages are deleted** when D4H stops returning them, at the end of each one's
  stage. A deleted qualification takes its awards with it, a deleted group its
  memberships, a deleted item its usages, and a deleted tag or item leaves its templates.
  [StaleRows](../lib/app/operation/refresh_d4h_data/stale_rows.ex) finds the rows, always
  within one team.
- **Members and activities are never deleted.** A member deleted in D4H keeps their
  contact details here. Attendance and tax credit letters point at them, and attendance
  links, scans, and no-shows point at activities.
- **A member D4H stops listing is marked retired.** D4H's `GET /members` leaves deleted
  members out, so the members stage sets `left_at` to the refresh time on any active
  member it didn't see (#72). It skips this when D4H returns no members at all. If D4H
  lists the member again, the next refresh copies D4H's `endsAt` back.
- **"Not a person" is SAR Duty's own field.** A team admin marks it on the member's
  Standing tab for a bot or a shared D4H account, and the members stage never writes it.
  `Member.people_query/1` leaves those members out of the dashboard's member counts and
  missing-details check, and the members list's missing-details filter.
  Take attendance's member list leaves them out as well. Logins and Team admins don't.
  The member page suggests it for a member with no email, no mobile phone, and no
  attendance.
- **An activity D4H stops listing is marked deleted** (#160). D4H leaves deleted
  activities out of `GET /events`, `/exercises`, and `/incidents`, and a fetch for one
  returns 404. At the end of each kind's stage, `UpsertActivities.plan_deleted/2` picks
  this team's activities of that kind D4H didn't list, and the stage sets
  `activities.deleted_at` to the refresh time. It
  skips a kind D4H returns none of. If D4H lists one again, the mark clears.
- Deleted activities are left out of the activity list, its years, the dashboard count,
  and letter hours. D4H already returns no attendance for them, so the attendance stage
  deletes theirs. Their page says "Deleted" and offers no actions. Take attendance
  and Travel send you back to it, a Take attendance page left open on one
  takes no scans, and `SendAttendanceToD4H` refuses it.
- Endorsements and group rules are never deleted by the sync. A rule for a deleted group
  is left unused; an endorsement naming a deleted qualification shows a warning on the
  endorsements page and on every group page that uses it.
- **A short fetch fails the refresh.** Every D4H list response has a `totalSize`. The
  adapter pages until the rows add up to it, and raises `D4H.Error` if a page comes back
  empty first, so the delete never runs on a partial list. Nothing local points at the
  deleted rows, so a row deleted by mistake loses nothing and the next refresh restores it.
  One gap remains: D4H pages by offset, so a row deleted in D4H mid-refresh shifts the
  next one out of view, and that row is gone until the next refresh.
- The team's place, time zone, and own field values (#1056) are copied when the team is
  created and at the start of every full refresh
  ([RefreshTeamDetails](../lib/app/operation/refresh_team_details.ex), #1076), not by
  the syncs: D4H moves no list head when they change. Its three names (#738) come
  from D4H's title only at sign-up; after that they are the team's own, and Refresh
  leaves them.
- Activity tags are stored as titles. Letter hours depend on the exact titles of the
  team's hours tags: `Primary Hours` and `Secondary Hours`, unless its organization
  names its own (#289). A team names any its organization leaves blank in **Settings →
  Hours tags**, and either can name an other tag for activities that count for no hours
  (#323). See `App.Model.Activity.hours_tags/1`. The team home's "Needs attention" counts
  published activities with none of them, one item per open year
  ([Service.Period](../lib/service/period.ex)). Only for a team with its primary or
  secondary tag in D4H.
- D4H refuses tags on a published activity: 409, "Resources cannot be updated once they
  have been published" (#358). Attendance and equipment on one still work. So a published
  activity's page offers no "Change tags", its "Change tags" page reads `published` fresh
  as it opens, and "Needs attention" sends untagged ones to D4H. D4H's `approved` flag
  isn't copied: it is true on every published activity, on teams with and without D4H's
  approval module, and refuses nothing more (checked on South Fraser and York Sunbury,
  2026-10-17).

## Pages that skip the copy

Some pages call D4H live instead of reading the database: activity attendance, team
settings refresh, and member photos. They use the team's key too.
Every write is a change set: see [change-sets.md](change-sets.md).

The sync also stores each member's D4H access level (`d4h_permission`) and status. That
decides who can log in: see [Who can log in](#who-can-log-in).

Group rule changes are another write. The review page sends them as a change set and
updates `group_members` right away rather
than waiting for the next refresh. See [group-rules.md](group-rules.md).

## Who can log in

Login is by a code, emailed, or texted when Twilio is set up (#142, #150, #241; the
link from #57 is gone). One field takes an email or a mobile number. A code is eight
digits, works once for 15 minutes, and dies after 5 wrong tries. A code sent in the last
minute stands, so a double tap sends one. `Web.LoginLimit` caps sends and misses per
email, number, and IP, and texts to one number at 30 a day. 20 wrong codes in 24 hours
block an email or number, and 50 an IP. Misses and texts are counted from the events
table (#975) and the 15-minute send caps in `rate_counts`
([App.RateLimit](../lib/app/rate_limit.ex)), so a deploy resets neither. A
blocked email's or number's owner gets an email saying so, but a browser that has logged in to it before (a signed
`_sarduty_known_browser` cookie) is never blocked by them, so nobody can lock a person out
of their own browsers (#176). A login lasts until the browser closes; only ticking "Remember
me on this computer for 60 days" (off by default) sets the 60-day cookie. A user reaches
a team when their email matches one of its managers in the local copy: a D4H Owner or
Editor who isn't retired and hasn't left
(`App.Model.Member.manager?/2`, and `App.Model.Team.get_managed_by/2` as a query). Losing
Owner or Editor in D4H loses access at the next sync, within 10 minutes. Admins reach every team, but
an admin logs in only while D4H lists their email as a current member of some team, any
permission (`App.Model.Member.current_email?/2`, #141). If D4H drops both admins, the way
back in is `bin/prod console` ([production.md](production.md)).

- **Security events.** Each login code request, the first request over a limit, each
  wrong code until a block, each block, login, and logout is an event with the client's
  IP and user agent, kept 90 days. So are failed sign-ups and the card check limit. The
  typed email or number is kept encrypted as `email_or_phone`, since the addresses tried
  show an attack's shape: one team's roster, role addresses, or a member's typo
  (2026-11-09). It's also kept as `who`, a keyed hash (`App.Model.Event.who/1`), which
  groups tries on one account however it was typed, and each IP as `ip_key`, IPv6 by its
  /64 as the limits count it. Both are indexed columns (#974). A team key change is kept
  two years. `/admin/events` lists the IPs (a /64
  as one) with the most wrong codes, limits, blocks, and failed sign-ups over the last 7
  days, and the emails and numbers with the most wrong codes and blocks. Each opens the
  events filtered to it, and the list searches by email or number.
- **A bot logs in like any member** (2026-10-30). Not a person changes counts and
  pickers, never access: a team admin marks the team key's account Not a person, and it
  stays on Team admins with its badge, since D4H made it an Owner or Editor.
- **Landing**: the page that asked for a login, else the team the user last opened
  (`users.last_team_id`), else their first. An admin with no team lands on `/admin`.
- `/teams/:subdomain/settings/admins` shows the team who can log in, with the same list on `/admin`.
- **New teams sign themselves up** at `/signup` (`App.Operation.SignUpTeam`): a D4H
  personal access token, or a Records access key ([records.md](records.md)), becomes the
  team key, and the person signing up must be a current Owner or Editor on that team
  there, at the email they give. The team goes live at once,
  its first refresh starts, every admin gets an email, and the signer gets a login code.

## Adapter notes

- The base URL is `https://<team.d4h_api_host>/v3/team/<d4h_team_id>`. The host is the
  team's D4H region; `D4H.regions/0` lists them.
- Every list endpoint goes through `reduce_pages` in the adapter, `size: 1000`. Page 0
  gives D4H's `totalSize`; the rest are fetched 4 at a time and handed on in order. It
  raises `D4H.Error` on a non-200 response or when the rows fall short of the total. A
  full attendance list took 35 s one page at a time and 15 s four at a time.
- Other calls read the body without checking the status. A bad key there surfaces as a
  `MatchError` in the refresh's error. #33 covers them.
- `Parse.datetime/1` expects D4H timestamps in UTC and raises on any other offset.

## Days without a time

D4H keeps four dates as a bare day at 00:00 UTC, whatever it is sent: a member's join
and leave dates (`startsAt`, `endsAt`) and an award's start and end. Read as a time,
that is the evening before on a Canadian clock (#1058). The adapter hands them over as
`Date`s (`Parse.optional_day/1`), and the copy stores each as the start of that day on
the team's clock (`Service.Convert.day_start/2`): 07:00 or 08:00 UTC in Vancouver. So
`joined_at`, `left_at`, and an award's `starts_at` and `ends_at` work like every other
time: show them in the team's zone, and compare them with `now`. A member stops counting
at midnight starting their leave day. Writes send the day back at 00:00 UTC
(`Parse.day_text/1`). D4H keeps an item's expiry as local midnight already.

- The database holds 08:00 UTC where D4H's API says 00:00 UTC. Same day.
- An award or item is good through its expiry day:
  `MemberQualificationAward.good_until/1` is its `ends_at` plus 24 hours.
- A new D4H field that is a day needs the same: a `Date` from the adapter, and
  `day_start/2` in its upsert.
- If a team's time zone changes (the nightly refresh copies it, #1076), the next
  refresh rewrites these dates, with a history row for each.
