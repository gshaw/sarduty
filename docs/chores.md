# Chores

Chores are time members give the team outside activities, such as fixing equipment or
board work (#341, closes #11). A member logs each one on Chores, the page team admins
accept or decline it on (#645). Accepting sends it to D4H, on its chore category's
activity for the month. They exist only on a team with member logins and chores turned on, in team settings'
Features tab; every team starts with both off (#463).

## Chore categories

A member picks a chore category when they log a chore
([ChoreCategory](../lib/app/model/chore_category.ex)). A team admin sets them up under
Settings, Chore categories: a name, which tax credit hours the chores count for (primary or
secondary), and other D4H tags, picked as on an activity's Change tags page.

- **The hours are a kind, not a tag title.** The event gets the team's primary or
  secondary hours tag (`Activity.hours_tags/1`) when SAR Duty creates it, so a renamed
  hours tag still works.
- **Tags go on an event when it is created and never change.** A category's new tags go
  on the next month's event. D4H refuses tag changes on a published activity (#356,
  #358).
- **A category is archived, never deleted.** Old chores keep it, and members cannot pick
  it. A team admin can restore it.

## Logging and deciding

A member logs a chore at `/teams/:subdomain/chores/new`: who did it, a chore category,
what they did, a date, and a time ([Chore](../lib/app/model/chore.ex),
[SaveChore](../lib/app/operation/save_chore.ex)).

- **Who did it lists everyone, and each gets their own chore** (#1102), the same in
  every other way, waiting. One claim for a gear day of 8 used to be 8 forms. The picker
  offers Add members' list, current members the team counts, with or without a login;
  `SaveChore.check_people/4` checks the same. The reader starts on it, even a member who
  is not a person. A member stays on it; a team admin can take themselves off. Nobody
  listed is told, and nothing goes to D4H until a team admin accepts.
- **Most chores are the reader's own**, so Who did it starts as one line, the reader,
  and Add others opens the picker. Once open it stays open, through Log and start
  another, which keeps the list. A member's Chores tab opens it with that member.
- **Chores logged together share a `logged_together_id`**, a UUID, and each records its
  logger, `logged_by_member_id`. Not "group id", which reads as a D4H group here. Chores
  logged before #1102 have neither, so nobody is recorded as their logger. There is no
  table of who was on a claim: what's left of it is the chores that still exist.
- **A team admin's Log chore opens from a member's Chores tab** with `?member=`,
  starting with that member alone, and goes back there. A member's `?member=` is
  ignored.
- **The label follows who's listed**: What you did, or What they did once anyone else is.

- **The time is typed as people say it**: 45m, 2h, 2.5h, 1h 30m, or 1:30, read by
  `Service.Convert.parse_duration/1` and stored as minutes. A bare number is hours up to 24, since most
  chores take an hour or more, and minutes over 24 (2026-10-29). The form shows what it
  read. It used to be a Minutes box, and members worked out 4.5 × 60 to log 270
  (2026-10-28).
- **Category is a combobox, each option with a line a team admin writes** about what it
  covers. Members picked different categories for the same work, so the line says which
  is which. Radios filled a phone's screen (#719). On a phone the list opens without the
  keyboard.
- **A new chore starts with no category.** The category decides primary or secondary
  hours, and a default gets left as is. Starting on the member's last category shipped
  in v406 and came out the same day (2026-10-29).
- **Log and start another** saves and opens the form again on the same date and
  category, with focus in What you did. Members often log 2 or 3 chores for one day.
  It was Log and add another until Add item got the same button (#1193).

- **Each chore is its own row.** D4H gets one attendance per member per event, but SAR
  Duty keeps every chore with its date and minutes. No start time.
- **A member's date is within the last 60 days and not in the future.** A team admin can
  set any date that has passed. Never the future, where D4H counts the hours as signed
  up, not attended.
- **A chore counts on the day it was done**, not the day it was logged, so its month
  and year are the ones it was done in.
- **Waiting, Accepted, Declined.** A member changes or deletes a chore only while it
  waits, and deletes a declined one once they have read why, a chore a team admin logged
  for them too. Change keeps the 60 days, so one a team admin dated earlier can be
  deleted but not changed. Accepted has no tag.
- **A team admin accepts waiting chores in one step** at `/teams/:subdomain/chores`, with
  the Review changes pattern: every row starts selected, and a cleared row stays
  waiting. A chore's own page accepts it, changes any field, or declines it with a
  reason the member sees, in any status, and links its D4H activity.
- **Another team admin should accept a team admin's own chores** (#697), but it is not a
  rule: a team with one team admin has no one else. Their own start cleared, and select
  all passes over them. Accepting one, on Chores or its page, takes a box, Accept my own
  chores, and SaveChore refuses it without one, checking the chore as it is now in its
  transaction. Declining needs none.
- **A chore logged together with one of yours is yours too** (#1102), in any status:
  a team admin on a gear day can't accept the others without the box, even once their
  own is declined. Logging chores only for others doesn't make them yours
  (`Chore.own?/2`). So a team admin can't delete their own declined chore while one
  logged with it waits: that would end the box for the rest. A team admin's own waiting
  chore has no Delete; declining is the undo.
- **Waiting shows a claim as one row** (#1102): everyone A to Z, the hours each and the
  total, and one box that sends its first chore's id. `SaveChore.accept/5` takes every
  waiting chore logged with any id it's sent, so a row whose first chore was declined
  since the page loaded still accepts the rest. A chore changed on its page stays in its
  row, with a hint for what differs ([WaitingChores](../lib/app/view_data/waiting_chores.ex)).
  The counts stay chores. Accepted and Declined stay a row per chore.
- **You marks the reader** on Waiting, Accepted, and Declined, as on Members and
  Certificates. It used to say Yours, the name of the switch's view too.
- **AI agents proposed chores** through the MCP from #595 until it became read-only
  (#627, 2026-10-26). The chores stay; their proposals were deleted (2026-10-28). MCP
  went in #1087.
- **Chores is one page for everyone** (#645), as [Where a feature goes](navigation.md#where-a-feature-goes)
  says. Anyone who is a member gets Log chore and Yours, their own chores by month with
  what a team admin decided. A member opens on Yours and gets nothing else. Before this,
  a member's chores were at `/me/chores`, and a team admin who is also a member looked
  for Log chore on Chores and didn't find it. Your membership keeps one line: the
  year's accepted time, what waits, and a link to Yours.
- **The form is one page**, `/chores/new` and `/chores/:id/edit`. A team admin changes
  any chore there; a member changes their own while it waits, and deletes it.
- **Team admins also get the chores by status**, Waiting, Accepted, and Declined, opening
  on Waiting. Accepted lists each D4H activity, newest month first, with its chores
  under it, so every chore stays one click from its page. Before this, an accepted chore
  showed only in its activity's totals and had no way back to its page (2026-10-23).
  After a change, the page opens on the view the chore is in now. Search finds a chore
  by its words.

## Filters

Team admins filter Waiting, Accepted, and Declined (#1116): a chore category and a
member, and on Accepted and Declined a period
([ChoreFilterViewModel](../lib/app/view_model/chore_filter_view_model.ex)). A team admin
who looks after the hall and gear accepts only those chores. Yours has none.

- **Category and Member are local ids** in the URL, `?category=7&member=4`, since a
  chore category has no slug. Another team's id is Page not found. Category lists
  archived categories too, since old chores keep theirs.
- **Member lists who has a chore in the view**, so it stays short as years pile up: on
  Waiting, who has one waiting; on Accepted and Declined, who has one in the period; with
  a category picked, in that category. A member picked stays listed with nothing to show.
- **Period is whole calendar months, this one included,** `1mo` to `12mo`, then each
  year with chores and All (`Service.Period.month_dates/3`). A chore belongs to the month
  it was done, so an activity shows whole or not at all. Accepted and Declined open on
  the last 12 months, which stays out of the URL. Waiting has no period: an old chore
  waiting never hides.
- **The filters follow you** between the tiles: Category and Member to every team view,
  Period between Accepted and Declined. Each tile counts its view with them on.
- **Filters that match nothing stay put** and say "No chores match".
- **Accept takes only the rows shown.** Waiting filters its rows
  (`WaitingChores.filter/2`): a row logged together shows whole when one of its chores
  matches, and is accepted whole. `SaveChore.accept/5` reads the rows again with the
  same filter, so a hidden chore's id added to the post stays waiting.
- **Accepted lists only the activities with a chore that matches**, and only those
  chores. The heading's Activity total counts the whole activity.
- **A chore decided on its page stays in sight**: one done before the last 12 months
  opens Accepted or Declined on its year, `?view=accepted&when=2025`.

## The send

Every team admin decision sends to D4H at once
([SendChores](../lib/app/operation/send_chores.ex)): accepting a chore, changing one, or
declining one. There is no separate send step. An earlier version made one activity per
send, so a team admin who accepted chores every day got an activity a day (2026-10-23).

- **One D4H event per chore category and month**
  ([ChoreEvent](../lib/app/model/chore_event.ex)). One category, since an event takes one
  hours tag. One month, so the event stays in one tax year and in the month its chores
  were done. Each decision puts the team's accepted chores on their months' events,
  making one when there is none, and sends the events that changed. No setting picks the
  period: Andrew said how often D4H gets events does not matter, and leaned to monthly
  (#341).
- **The event is titled and dated for its month**: "Chores: Equipment maintenance,
  October 2026", at 00:00 on the 1st in the team's time zone. It used to sit on the last
  chore's day, so it moved with each chore; on the 1st it stays put and keeps D4H's
  calendar tidy (team admin, 2026-10-24). It lasts no time at all: members' hours are on
  their attendance, and an event as long as the largest total looked like a real
  activity on D4H's calendar (Andrew, 2026-10-23). D4H and Records take an event that
  ends when it starts, and attendance that runs past its end (tried on #02228,
  2026-10-23). Never in the future, where D4H counts attendance as signed up: the 1st
  is never after a chore in its month.
- **One attendance per member**, from the event's start, for their total. The description
  lists every chore, grouped by member, as HTML: D4H keeps lists and paragraphs but
  strips tables.
- **SAR Duty owns the event and rebuilds it on each send**
  ([BuildChoreEvent](../lib/app/operation/build_chore_event.ex)). A send makes the title,
  the times, the description, and each member's attendance match; anyone else's
  attendance is deleted, and so is a member's second row, since D4H lets a member attend
  one activity twice (tried on #02228, 2026-10-21). D4H is read only for ids, so edits
  made there are replaced. An event deleted in D4H is made again.
- **Declining is the undo.** A declined chore leaves its event, and the send takes its
  hours off. An event left with no chores stays a draft with no attendance, since D4H's
  API cannot delete an event.
- **Tags are set when the event is made, and never changed.** Then it is published, last,
  once its attendance is in. Sending changes makes it a draft, changes it, and publishes
  it again.
- **When D4H will not publish**, the event stays a draft. The send counts as done, with a
  note beside it, since SAR Duty counts a draft's hours all the same. D4H does not: its
  statistics take only published activities, so the team publishes the draft,
  with Publish activity on its page or in D4H.
- **Why South Fraser's publish failed.** D4H answered 409 to every publish from the API
  (#02228, 2026-10-17 and 2026-10-21) while D4H's own Approve button worked. BCSARA, the
  organization, had set a forced approval message long ago, and South Fraser's own
  approval message setting, in D4H's admin area, was off. Turning it on (2026-10-25)
  let most chore events publish, but not all: 3 sends on 2026-10-27 and 2026-10-28 got
  the same 409. Those events' tracking number was null, and D4H won't publish an
  activity whose tracking number is null; "" publishes (2026-10-28, on #02251). So SAR
  Duty sends "" for none, and every chore send sets it. For any other cause of that
  409, the note says to approve it in D4H.
- **Nothing locks an event.** D4H's `approved` flag mirrors `published` on every team seen
  (#358), so the first version, which stopped sending an approved event, stopped at the
  first published one.
- **A send that does not go through** leaves its event with changes to send and D4H's
  error beside it. The Chores page then shows Send changes, and the team home a warning.
  The next decision tries it again too.
- **A team's sends run one at a time** (`App.Lock`), on both servers, so two team admins
  accepting at once cannot make a month's event twice.
- **Each send of an event is a change set** of source `chores`, so it shows in the
  activity's and each member's history.

## Where else chores show

- **A chore's page** says who logged it, when that isn't its member, and lists Others on
  this chore, each linked, with its status. Yours and the Chores tab say "With 1 other"
  and "Logged by Alex Chen" under the category.
- **A member's Chores tab** (#1102), `/teams/:subdomain/members/:id/chores`, on a team
  with chores on: the year's accepted time and what waits, and every chore for a team
  admin, with Log chore. A member sees only the accepted ones, as they count.

- **Team home**: for team admins, "N chores to accept" under Needs attention, and a
  warning when a chore activity is out of date in D4H. The count leaves out the reader's
  own chores, which another team admin should accept, unless no other team admin can
  (`Chore.count_to_accept/3`). Chores in the side navigation has no count (#698): a
  team admin whose own chores wait would see one they shouldn't act on. For a member, a
  declined chore under For you to do until they delete it.
- **Activities**: chore activities are their own kind, Chores, though D4H holds them as
  events (#575). A Chores tile beside Events lists them, with each one's members' total as
  its duration, since the activity lasts no time. All includes them; Events leaves them
  out. The tile shows on a team with chores on, or one with chore activities in the view. The
  activity's page says Chores too. SAR Duty knows them by its chore events
  (`ChoreEvent.totals/1`), never by tag: each category picks its own tags.
- **Your membership**: the member's 5 latest chores, with New chore and a link to all of
  them (#406).
- **The tax credit letter and the year page** add chore rows up and never put them on
  the timeline where overlapping time counts once (#584): every chore row starts at
  00:00 on the 1st, so a member's categories would overlap each other. A sent chore's
  activity carries its category's hours tag, which says primary or secondary. #594
  explains the count publicly.
