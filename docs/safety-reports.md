# Safety reports

A team's D4H health and safety reports (#841): a report of an injury, an illness, loss,
damage, or a near miss. The design is on #841; it's built in four steps. Step 1 copies
the reports from D4H. Step 2 (#1152) lets members write them and team admins accept or
decline them into D4H. Step 3 (#1153) sets who answers each of D4H's report fields, so
an accepted report has the answers D4H needs to approve it. Steps 2 and 3 ship
together.

## Turning it on

- Team settings' Features tab has a Safety reports switch, off on a new team
  (`teams.safety_reports_enabled`). It doesn't need member logins; members write
  reports only while member logins are on.
- Turning it on reads the reports from D4H at once, as the whiteboard's switch does. The
  read sets only whether D4H answers (`teams.d4h_safety_reports`), never the switch, so
  a switch turned off while it reads stays off.
- D4H answers 403 when the team has its Health and Safety module off. The switch stays
  on and says so, and the side navigation link and the pages go until D4H answers
  again. The night's refresh asks again every night.
- A SAR Duty Records team gets the same switch, reads, and writes. Records serves D4H's
  reports, categories, severities, report fields, approval, and documents in D4H's
  shapes and follows its rules (sarduty-records #62), so SAR Duty has no Records
  exception here. Records' categories and severities are D4H's six defaults, and its
  Health and Safety is always on, so a Records team never sees the D4H-off line.
- Turning it off takes away the link and the pages and stops the reads. The copy stays.

## The copy

[UpsertSafetyReports](../lib/app/operation/refresh_d4h_data/upsert_safety_reports.ex)
copies the organization's categories and severities, and every report D4H lists for the
team, with when it happened, its category and severity, D4H's three texts
(description, cause, measures), its address and pin, the activity it names, and its
field values. How fresh it is: [d4h-sync.md](d4h-sync.md#safety-reports).

- **Accepted** is a report D4H has approved, and **Waiting** one it hasn't. A report
  written in SAR Duty is in SAR Duty only until a team admin accepts it; **Declined**
  never leaves SAR Duty.
- The copy replaces only what it copies, so a report keeps who wrote it, who decided it
  and when, and why it was declined.
- D4H keeps neither who approved a report nor when: an approved report's `approvedAt` is
  always 1970-01-01. SAR Duty keeps who accepted one and when, for reports accepted in
  SAR Duty.
- The texts are kept as typed, line breaks and any HTML tags included, and shown as
  plain text.
- A report's fields are D4H's `HealthSafetyReport` custom fields, copied with the team's
  other fields ([custom-fields.md](custom-fields.md)). They show only on a report's page.

## Writing one

- A member writes one from Safety reports' Write report, or from an activity's Write a
  safety report, which opens it with `?activity=` and the activity filled in, once it
  has started, however old. They pick an activity from the last 60 days, or none, when
  it happened,
  where, the category and severity, and D4H's three texts. Only what happened is asked
  for besides the date, category, and severity. Nobody writes one anonymously.
- The fields set to The person reporting are asked after the three texts, and a team
  admin changing a report gets the team admin's too.
- Up to 5 photos or PDFs, each prepared as a certificate's is (`Service.MemberFile`): a
  photo becomes a JPEG with its metadata gone. They're in the file store (kind `safety-report`, [files.md](files.md)), never the database, and only while the report
  waits: accepting sends them to D4H as documents, and accepting or declining deletes
  SAR Duty's copy. Once in D4H they show from there, as below.
- The member changes or deletes their report while it waits, and deletes a declined
  one. A team admin changes or deletes any waiting one written in SAR Duty.

## Who answers each field

Team settings' Safety reports tab, a tab while safety reports are on, sets each report
field's Filled in by (`custom_fields.filled_by`,
[SafetyReportField](../lib/app/model/safety_report_field.ex)). It's SAR Duty's own: D4H
has no such setting, and the copy keeps it.

- **The person reporting** answers it on Write a safety report. Never a restricted
  field, which D4H keeps for team admins.
- **A team admin** answers it on the report, before accepting it. Save answers keeps it
  waiting, for an answer that takes days, but not while a send has steps left. A field
  starts here.
- **SAR Duty** fills in the name, mobile phone, or email of the member who wrote the
  report, or of the team admin who accepts it: their member details, or their email
  when they aren't one of the team's members. They're filled in as it's accepted, and
  only into a text field: a date, number, or choice is never one. A
  mandatory one SAR Duty has no detail for, such as the reporter's name on a report
  written in D4H, is asked of the team admin instead.
- **Nobody**: SAR Duty leaves it out. Never a mandatory field.
- When D4H makes a field restricted after it was set to The person reporting, or
  mandatory after it was set to Nobody, a team admin answers it.
- BCSARA's six reporter and approver fields ("Report compiled by", its phone and email,
  and the three for "Report approved by") start on their SAR Duty answer, matched by
  title on any team when the fields are copied, and only while nobody has set them. NB's are like them with other titles, set by
  hand.
- D4H won't approve a report with a mandatory field empty (#841 live test 3). Those
  fields say Needed to accept, Missing in amber while empty, and Accept report waits
  until every one has an answer, SAR Duty's included.
- BCSARA's three "If NO, what action is required?" share one title, so only D4H's order
  and hints tell them apart.
- A report written in D4H names who wrote it from the field set to the reporter's name,
  as text, on Safety reports and its page.

## Accepting and declining

- Any team admin accepts a report, one at a time. There's no Accept all: each report
  is read before it goes to D4H.
- Accepting is one change set (source `safety_reports`,
  [change-sets.md](change-sets.md)): create the report with every field's answer,
  attach each file, approve it.
  The rows after create say `created_in_set` and get the new report's id as they apply.
  A row that fails stops the rest, which fail saying a step before them didn't go.
- When D4H took the report but a later step didn't go, the page says what's left and
  offers Send again, which sends only those rows. When D4H never took it, nothing is
  left and Accept sends it again as it is now.
- A file the store lost before it was sent can't come back, so the send stops before
  approving and names it. Accept without it sends the rest, and the page names the lost
  files after. One the store can't read just now fails its row, for Send again.
- Who accepted it is the team admin who started the send, even when another sends the
  steps left: SAR Duty filled in the first one's details.
- An accepted report's change can't empty a field D4H needs: D4H would refuse to
  approve it again.
- A team admin's own report takes a box to accept it, and Needs attention leaves it
  out unless no other team admin can accept it, as for chores (#697).
- A report written in D4H and not approved is Waiting too. Accepting it sends the
  answers that changed, then approves it; it's never declined or deleted in SAR Duty.
- Declining takes a reason, which the member sees. Accept and Decline both go back to
  Waiting, so a team admin works through the queue.
- Change report on an accepted report unapproves it in D4H, changes only what changed,
  and approves it again. An accepted report is never declined or deleted in SAR Duty.

## The dev teams

`tools/dev-teams.exs` gives Coast Range SAR four made-up reports in Records: three
accepted, tied to Injured mountain biker, Fallen climber, and none, and one from Missing
hiker still waiting. WESARA owns BCSARA's 20 report fields, 10 mandatory, as D4H gives a
BC team its organization's, and each accepted report answers them. A Try a demo team has
neither yet (`App.CoastRange.build/2`'s `safety_reports: true`). Turn the switch on in
Features to copy them.

## Who sees them

Team admins see every report. A member sees only their own, under Yours, and a team
admin viewing as a member sees only that member's. Reports hold injuries and illness,
so what a report says never reaches an organization's space, an email, Reports, MCP, or
AI writing. Every report column that holds what someone wrote,
where, or a field's answer is `redact: true`, and a list read that fails never puts
D4H's answer in its error.

- The Dashboard's Needs attention counts every waiting report, written in D4H too, as
  Waiting does, and a member's For you to do links their declined ones until they delete
  them.
- Search finds a report by its texts, for team admins only ([search.md](search.md)).
- An activity's page lists its reports, by category and day with their status, for
  team admins only. Everyone who writes reports gets Write a safety report in its
  Actions.
- The team admins on Notifications' Safety reports row, every team admin until a team
  picks fewer, get one email per report the moment a member sends it, never their own
  ([notifications.md](notifications.md)). It says who, the category, severity, and
  when, with a link, never what happened (`App.Mailer.SafetyReportMailer`).

## The pages

- **Safety reports**, `/teams/:subdomain/safety-reports`, after Chores in the side
  navigation. Team admins get Waiting (oldest first), Accepted, and Declined (newest
  first by when it happened), and Yours; a member gets only Yours.
- **A report**, `/teams/:subdomain/safety-reports/:id`, on the record layout: its facts
  beside what happened, the cause, what was done, its photos and PDFs, and its
  fields, then Accept and Decline.
- **Write or change one**, `/teams/:subdomain/safety-reports/new` and `/:id/edit`.
- **A photo or PDF**, `/teams/:subdomain/safety-reports/:id/files/:file_id`, while the
  report waits, with the same sandbox headers as a certificate (`Web.FileResponse`).
- **A photo or PDF in D4H**, `/teams/:subdomain/safety-reports/:id/documents/:document_id`:
  one an accept sent, or one added in D4H. The report keeps their list
  (`safety_reports.documents`), copied with the reports, and SAR Duty fetches the file
  from D4H with the team's key each time, as a certificate's (`App.Operation.LoadDocument`).
  An accept lists the files it sent at once, so they stay on the page before the next
  copy. Only who sees the report gets its files: a member their own, team admins all,
  though D4H shows them only to team admins.

## The steps left

1. Copy, and read the accepted reports. Built.
2. Members write reports, and team admins accept or decline them into D4H, with photos.
   Built.
3. Team settings' Safety reports tab: who answers each field. Built.
4. The activity page's reports, and the email to team admins. Built.
