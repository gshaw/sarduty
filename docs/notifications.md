# Notifications

A notification is an email SAR Duty sends team admins when a member sends the team
something (#847). Team settings › Notifications says who gets each one: every team
admin, the team admins a team admin picks, or nobody. The kinds are in
[App.Notification](../lib/app/notification.ex).

| Notification      | When it goes      | With nothing saved |
| ----------------- | ----------------- | ------------------ |
| Get help messages | At once           | Nobody             |
| Certificates      | One email at 7:00 | Nobody             |
| Chores            | One email at 7:00 | Nobody             |
| Safety reports    | At once, each     | Every team admin   |

Certificates, chores, and safety reports show only on a team with that feature on.

## Who can get one

Team admins who use SAR Duty: the team's team admins, as the Admins tab lists them, with
an email, whose login has opened a team page as a team admin, or is a SAR Duty admin's
(`Member.get_notified_managers/2`). The team admin emails about organizations and ID
cards (#1129) go to the same people. D4H Editors who never log in get nothing. On a Try
a demo team every team admin counts, since its people have no logins.

## Who gets it now

Read when it is needed, never stored (`TeamNotification.recipients/4`):

- **Every team admin** is everyone above at that moment, so someone who becomes a team
  admin and logs in gets them without a change here.
- **Team admins you pick** is the picks who are still one of them.
- **When every pick is gone**, certificates, chores, and safety reports go to every team
  admin until someone picks again. Get help doesn't: its picks are the team contacts it lists, and
  Needs attention asks the team to pick them.
- Two who share an email get one email between them.

## Get help

Get help's picks are the team contacts. Get help lists them and sends a member's message
to them while the member waits, as before (#780). Before #847 a team contact could be any
member; the migration carried over only contacts who were team admins who had logged in.

## Safety reports

One email per report, the moment a member sends it (#841): reports are rare, and each
one matters. `SaveSafetyReport.write/4` reads who gets it and queues one
`SendSafetyReportEmailWorker` each in the report's transaction, leaving out anyone with
the writer's email. A send checks again that its reader still gets them and the report
is still there. It says who sent it, the category, severity, and when, with a link,
never what happened.

## The morning email

At 07:00 on the team's clock, for certificates and chores separately, each person who
gets it gets one email listing what members sent from 07:00 the day before to 07:00 that
day that still waits. Nothing waiting, no email. It names each item's member and day,
never what they did, the file, or a note
([NotificationMailer](../lib/app/mailer/notification_mailer.ex)).

- **Never your own.** It leaves out what anyone with the reader's email sent: their
  certificates, and chores that are theirs, logged by them, or logged together with one
  of theirs.
- **Once.** An item is in at most one morning email. One nobody accepts stays on the
  Dashboard and isn't sent again.
- **Three jobs.** `ScheduleNotificationsWorker` runs every hour and queues one
  `DispatchNotificationWorker` per team, kind, and day once it is 07:00 there; the
  dispatch is unique, so later runs add nothing. The dispatch reads who gets it and
  queues one `SendNotificationWorker` each, also unique. A send checks again that its
  reader still gets it, and tries 5 times over a few hours.
- **Late runs.** A run missed over a deploy heals with the next hour, with the same
  window, until midnight on the team's clock. A morning missed past midnight isn't sent.

## Adding the next notification

1. Add the kind to `App.Notification`: its name, line, page text, when it goes, and
   whether it falls back to every team admin, and who it starts with
   (`App.Notification.starts/1`). No migration: no row is the start.
2. Say who gets it where it happens: `TeamNotification.get_recipients/3`. An at-once
   kind sends in a job queued in the operation's transaction, as safety reports do. A
   morning kind adds its query to `SendNotificationWorker`.
