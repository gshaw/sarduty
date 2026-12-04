# Safety reports

A team's D4H health and safety reports (#841): a report of an injury, an illness, loss,
damage, or a near miss. The design is on #841; it's built in four steps. Step 1, this
one, copies the reports from D4H and shows the accepted ones to team admins. Nobody
writes or accepts a report in SAR Duty yet.

## Turning it on

- Team settings' Features tab has a Safety reports switch, off on a new team
  (`teams.safety_reports_enabled`). It doesn't need member logins.
- Turning it on reads the reports from D4H at once, as the whiteboard's switch does. The
  read sets only whether D4H answers (`teams.d4h_safety_reports`), never the switch, so
  a switch turned off while it reads stays off.
- D4H answers 403 when the team has its Health and Safety module off. The switch stays
  on and says so, and the side navigation link and both pages go until D4H answers
  again. The night's refresh asks again every night.
- A SAR Duty Records team gets the same switch and the same reads. Records serves D4H's
  reports, categories, severities, and report fields in D4H's shapes and follows its
  rules (sarduty-records #62), so SAR Duty has no Records exception here. Records'
  categories and severities are D4H's six defaults, and its Health and Safety is always
  on, so a Records team never sees the D4H-off line.
- Turning it off takes away the link and the pages and stops the reads. The copy stays.

## The copy

[UpsertSafetyReports](../lib/app/operation/refresh_d4h_data/upsert_safety_reports.ex)
copies the organization's categories and severities, and every report D4H lists for the
team, with when it happened, its category and severity, D4H's three texts
(description, cause, measures), its address and pin, the activity it names, and its
field values. How fresh it is: [d4h-sync.md](d4h-sync.md#safety-reports).

- **Accepted** is a report D4H has approved, and **Waiting** one it hasn't. Waiting
  reports are copied, and no page shows them until step 2.
- D4H keeps neither who approved a report nor when: an approved report's `approvedAt` is
  always 1970-01-01. Step 2 keeps who accepted one and when, for reports accepted in SAR
  Duty.
- The texts are kept as typed, line breaks and any HTML tags included, and shown as
  plain text.
- A report's fields are D4H's `HealthSafetyReport` custom fields, copied with the team's
  other fields ([custom-fields.md](custom-fields.md)). They show only on a report's page.

## The dev teams

`tools/dev-teams.exs` gives Coast Range SAR four made-up reports in Records: three
accepted, tied to Injured mountain biker, Fallen climber, and none, and one from Missing
hiker still waiting. WESARA owns BCSARA's 20 report fields, 10 mandatory, as D4H gives a
BC team its organization's, and each accepted report answers them. A Try a demo team has
neither yet (`App.CoastRange.build/2`'s `safety_reports: true`). Turn the switch on in
Features to copy them.

## Who sees them

Only team admins. Reports hold injuries and illness, so nothing about a report reaches
a member, the Dashboard, an activity's page, an organization's space, an email, Reports,
or AI writing. Every report column that holds what someone wrote, where, or a field's
answer is `redact: true`, and a list read that fails never puts D4H's answer in its
error.

## The pages

- **Safety reports**, `/teams/:subdomain/safety-reports`, after Chores in the side
  navigation: every accepted report, newest first by when it happened.
- **A report**, `/teams/:subdomain/safety-reports/:id`, on the record layout: its facts
  beside what happened, the cause, what was done, and its fields.

## The steps left

1. Copy, and read the accepted reports. Built.
2. Members write reports, and team admins accept or decline them into D4H, with photos.
3. Team settings' Safety reports tab: who answers each field.
4. The activity page's reports, and the email to team admins.
