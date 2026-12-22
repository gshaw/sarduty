# Writing for SAR Duty

The rules for every word a person reads in SAR Duty: pages, buttons, labels, hints, errors,
flash messages, emails, PDFs, and wallet passes. Agents follow them when they write or
change any of that text. They do not cover code comments, commit messages, or docs.

The guide is about words, not layout. Where something sits on a page belongs with the
design: the feature's issue, then the component's page in `/styles`. If a line here would
change when the layout changes, it does not belong here.

Adminland's pages follow these rules too, but they are for the people who run SAR Duty
and can use the docs' words for its internals, such as the 10-minute sync. Text for AI,
such as the `/agents` pages and AI writing's prompt, uses the glossary and names fields
and formats where a model needs them.

Check new or changed text against [the checklist](#checklist) before you commit.

## Who reads it

Search and rescue team managers and members. They are volunteers, often tired, sometimes
reading on a phone at a trailhead, and not all of them read English first. They want to
finish a task and leave. Write so a reader understands each sentence the first time.

## Voice

SAR Duty sounds like a calm team-mate who knows the system: it says what happened and what
to do next, then gets out of the way. It does not sell, apologize, or celebrate.

- Say what is true now, in the reader's words: "Tags sent", not "Your request was
  processed".
- Name the way forward: "Taking attendance closed at 23:00. Ask a team admin to add anyone
  missing."
- Give a reason only when it changes what the reader does: "Members file by April 30."

## Rules

1. **Put what matters first.** The result or the action, then the reason. "Attendance
   cannot be changed. The activity is published." Not "Because the activity is published,
   …".
2. **Keep sentences short.** At most 20 words in instructions, warnings, and errors, and 25
   anywhere else. If a sentence needs "and" twice, split it.
3. **One instruction per sentence.** Steps are a numbered list with one action each.
4. **Use the active voice and say who acts.** "SAR Duty refreshes every night",
   not "Data is refreshed nightly". Instructions use the imperative: "Paste the report".
5. **Use the words in [the glossary](#glossary), every time.** One word for one thing, and
   one meaning for each word. Never switch to a synonym for variety.
6. **Use common words.** Write "use", "before", "to", and "about", not "utilize", "prior
   to", "in order to", and "regarding". [Words to avoid](#words-to-avoid) lists more.
7. **Write negatives in full in instructions, warnings, and errors**: "cannot", "do not",
   "is not". People skimming misread "can't" and "don't" as their opposite, and there a
   misread "not" leads them to do the wrong thing. Elsewhere a negative contraction is fine
   when its meaning cannot flip, such as a button beside its opposite: "I'll be there" and
   "Can't make it". Positive contractions such as "you'll" and "it's" are fine anywhere.
8. **Use sentence case everywhere.** Headings, page titles, buttons, labels, tabs, and
   menu items: "Create letter", "Tax credit letters", "Change password". Proper nouns keep
   their capitals: D4H, SAR Duty, CRA, Apple Wallet.
9. **Write numbers as digits**, including one to nine: "3 changes", "1 member". Use
   `Service.Format.count/2` so the noun agrees with the number.
10. **Every value people read comes from a `Service.Format` function.** Never write a
    number and its unit by hand, such as `{days} days`; a test fails if you do. Dates put
    the month first ("Sep 28, 2025", or "September 28, 2025" in letters), times use the
    24-hour clock ("14:05"), and durations read "212h 30m", never "212:30" or "212.5
    hours". No formatter fits? Add one. The style guide's Values page, `/styles/values`,
    runs every formatter on an example. Short units are the same everywhere, in text and
    in URLs: `s` second, `m` minute, `h` hour, `d` day, `mo` month, `y` year. A month is
    never `m`, which is minutes in "1h 30m": Last 3 months is `when=3mo` (#1116).
11. **Talk to the reader as "you".** Say "your team" and "your access key". Use "we"
    only for SAR Duty the service, and rarely. Words the reader says are in their own
    voice: the reply buttons ("I'll be there") and a box they check to agree ("I'll use
    this token only with…").
12. **Be plain, not cheerful.** No "please", "sorry", "oops", "simply", "just", "easily",
    exclamation marks, or jokes. Say what happened and what to do next.
13. **Never blame the reader.** "Enter a date", not "You entered an invalid date".
14. **No Latin abbreviations or symbols for words.** Write "for example", not "e.g.", and
    "and", not "&". Do not end a list with "etc."; list everything or say "such as".
15. **Use Canadian spelling in text people read**: colour, centre, kilometre, licence (the
    noun), cheque, defence, catalogue, travelled, cancelled. Keep "-ize" endings: organize,
    authorize. Code stays in US spelling: identifiers, CSS classes and tokens, routes,
    comments, and commit messages say `color`, not `colour`.
16. **Name D4H or SAR Duty Records only where the reader must go there, or where it
    refused or did not answer.** Say what changed, not where: "This member has this award
    already", not "D4H has this award already". Use the verbs both share: refresh and
    send. Name the service to send the reader there to act, as in "Unpublish it in D4H
    first" or "Open in D4H". Name it as the actor when it says no or goes quiet, so the
    reader knows where the fix is: "D4H refused it: Forbidden (403)". Take the name from
    the team: `@service` on a team page, `D4H.service_name/1` elsewhere, and
    `D4H.error_text/2` for an error from the service. A test fails on "D4H" written into
    text. A Records team changes its activities and awards in SAR Duty, so never send it
    to Records for those.
17. **A link to D4H says "Open in D4H" when it opens the page's own record**: the
    activity, member, item, or qualification the page is about, or the team on its
    dashboard. One that opens something else names it: "Open member in D4H" on a
    certificate, "Open location bookmarks in D4H" on places. Never "Open D4H activity".
    In a sidebar's Actions it goes last, as an action link with the arrow
    ([/styles/typography](https://sarduty.com/styles/typography)). In an action row under
    a title or a heading it's a gray button with the external icon
    ([/styles/page-actions](https://sarduty.com/styles/page-actions)). A Records team gets
    none.

## Patterns

**Buttons.** A verb and its object, three words or fewer, saying what happens: "Create
letter", "Save settings", "Send 3 changes". Never "Submit", "OK", "Yes", "Go", or "Click
here". A glossary term counts as one word: "Download tax credit letter". A file is
"Download", never "Get": "Download membership letter". A list's Add, a button or a link,
is the verb and the list's noun, with no article and never "New": "Add certificate",
"Log chore", "Add report". The button that confirms a delete names the thing: "Delete
endorsement". Never a name someone typed, such as a group's or a team's: it can run to
any length, and a button doesn't wrap. Name it in the question or the hint instead. The
reply buttons are the exception: see [Invitations and
attendance](#invitations-and-attendance). So is a button for checked rows, which counts
who it reaches and may take a fourth word for it: "Remove 1 from group", "Mark 3 as
retiring".

**Links.** The link text says where it goes and makes sense out of context: "tax credit
letters for 2025". Never "here", "click here", "more", or "this page".

**Published.** Say which record: "This activity is published", "The task report is published". Never a bare "Published" where an activity and its letters or forms could both be meant. D4H's step in a workflow is "Publish in D4H".

**Naming the interface.** Name a button, tab, filter, or option as it reads, capitals and
all: "Set its hours with Change tags", "select All under Period". Name a page with the
glossary's words, in lowercase mid-sentence: "Save it in team settings". Never say where a
thing is on the page, such as "the button on the right".

**Labels.** A short noun phrase with no colon: "Mailing address". Mark optional fields with
"(optional)" after the label. Do not mark required fields.

**Hints.** One or two short sentences under the label. Give an example of the format:
"Latitude and longitude, like 49.75533, -123.13110." A field with a hint shares a row only with
one whose hint is about as long ([Two on a row](https://sarduty.com/styles/forms#two-on-a-row)).

**Choices for checked rows.** One list headed "For the checked members", in the Actions
order: changes, then sends, then Remove last. Each label starts with a verb: Mark absent,
Ask for a reply. Each hint says what happens to the checked, with counts, and names who it
skips or what they lose: "Emails “Will you be there?” to the 2 checked with no reply. 1
has replied." With nothing checked, the same sentence without counts. A choice that
reaches nobody checked greys out and says why. Nothing is picked at the start, and a choice
that greys out leaves nothing picked: the list never picks a change for the reader. A
choice that needs a value, such as Add to group's group, shows its box beside it once
picked. It never greys out, since another value could reach someone: the button greys
instead, and says why beside it. The button counts who it reaches. See the [action bar](https://sarduty.com/styles/action-bar) for where the button
goes.

**Error messages.** Say how to fix it, starting with the verb: "Enter who authorizes tax
letters", "Select a year", "Phone must be 10 digits". Never "invalid", "error", "failed",
or "something went wrong" alone. The message in the error summary and on the field is the
same text. When D4H or SAR Duty Records refuses or does not answer, name it and say what
to try: "D4H did not answer. Try again." `D4H.error_text/2` writes both.

**Success messages.** What changed, in the past tense, with the count: "4 attendance
changes sent". No "successfully". A success message confirms what the person's own
action did, even when the page also shows the change. Skip it only where the page has
its own confirmation, such as a reply's "Signed up".

**Confirmations.** Before a change that cannot be undone, name the thing and what happens:
"Delete First Aid? It comes off ID cards and the rules of Callout." The buttons are the action
("Delete endorsement") and "Cancel". For many members, name up to 3; past that, a line for
each group by what happens to it, with its count, and a line for those it leaves out
([/styles/confirm-dialog#many](https://sarduty.com/styles/confirm-dialog#many)).

**Warnings.** The consequence first, then what to do: "Attendance cannot be changed once
the activity is published. Unpublish it with Change activity first."

**Empty states.** Say why it is empty and what to do: "No tax credit letters for 2025 yet.
Create one from the member list." Not "No results".

**Slow work.** Name the slow thing: "Refreshing…", "Calculating driving distances
for 14 members…". Not "Loading…" or "Please wait". A slow button says what it is doing
until the answer comes, with its own verb: "Saving…", "Adding…", "Removing…". An email or
a send says "Sending…". See `/styles/button#slow`.

**Page titles.** The page's `h1`. A tab or step under a record adds its name after a middle
dot: "Avery Chen · Standing", "Training night · Take attendance". The browser title adds
" · SAR Duty".

## Invitations and attendance

D4H keeps an attendance row for each member added to an activity. Name its status with
these words, which change when the activity starts:

| D4H status | Before it starts | Once it starts |
| ---------- | ---------------- | -------------- |
| Requested  | No reply         | No reply       |
| Attending  | Signed up        | Attended       |
| Absent     | Can't make it    | Absent         |

Only `Attendance.attended/2` makes a member attended. "Absent" is only for an activity that
has started, such as a no-show Take attendance marks. Never call a reply "absent", and never call a
member who signed up "attending".

- **Counts** use the same words: "23 signed up" before it starts and "23 attended" once it
  starts. With nobody: "Nobody has signed up yet." and "Nobody attended."
- **Replies.** An invitation asks "Will you be there?". The member answers with two buttons
  in their own voice: "I'll be there" and "Can't make it". Once they
  answer, the buttons give way to their reply, "Signed up" or "Can't make it", and
  "Change". That is the confirmation, in the app and after replying from an email: no flash
  message and no thank-you line. Replies close when the activity starts.
- **Members who are not invited** see nothing about invitations. Never "Not invited".
- **On Take attendance**, members who signed up and have not arrived are "Yet to arrive".
- **Adding and emailing.** A team admin adds members to an activity; adding sends nothing.
  Ask for a reply lists who gets an email and why the rest do not; it emails “Will you be
  there?” only to members with no reply. Send an update emails the members checked the
  team admin's message, whatever their reply, before or after the start. Team admins ask
  for a reply; members get invitation reminders, and their settings and emails say so. A message is the team admin's own words, plain
  text, up to 300 characters.

## Glossary

Use the term in the first column. The second column lists words that mean the same thing
and must not be used for it.

| Use                                 | Not                                            | Meaning                                                                                                  |
| ----------------------------------- | ---------------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| SAR Duty                            | SARDuty, Sar Duty, the app, the system         | This service.                                                                                            |
| D4H                                 | d4h, D4H Decisions, D4H Technologies           | The team's system of record.                                                                             |
| SAR Duty Records                    | the store, hosted D4H, Records app             | Where a team without D4H keeps its records. "Records" alone only after the full name on the page.        |
| team                                | unit, group, chapter                           | A search and rescue team using SAR Duty.                                                                 |
| member                              | user, responder, volunteer, person, personnel  | A person on the team's D4H roster.                                                                       |
| account                             | user, login, profile                           | What a person logs in to SAR Duty with.                                                                  |
| your membership                     | member area, your details, profile, my page    | A member's own page on one team: their activities, qualifications, ID card, letters, and details.        |
| account settings                    | your settings, profile, preferences            | The page for your own login and settings, the same on every team, such as your maps app.                 |
| passkey                             | security key, WebAuthn, FIDO, biometric login  | A second way to log in, saved on a phone, computer, or password manager. Codes still work.               |
| team settings                       | settings (alone, in the menu), admin settings  | A team's settings, for its team admins: General, Admins, Members, and more.                              |
| team admin                          | administrator, manager, superuser              | A person who can change the team's settings. On a D4H team, a member D4H makes an Owner or Editor.       |
| Owner, Editor                       | owner, editor                                  | D4H's access levels that make a member a team admin. Capitalized, as D4H writes them.                    |
| SAR Duty site admin                 | SAR Duty admin, superuser, staff               | A person who runs SAR Duty and can open every team: Gerry Shaw and Andrew Wallwork.                      |
| Adminland                           | SAR Duty admin, admin panel, admin (alone)     | The area where SAR Duty site admins run SAR Duty, at /admin, with a key icon. Never the people.          |
| team contact                        | support contact, help contact, support person  | A team admin picked to get Get help messages. Get help lists them.                                       |
| notification                        | notice, alert                                  | An email SAR Duty sends team admins when a member sends the team something.                              |
| Get help                            | support, contact us, help desk                 | The page that sends a question to the team contacts or the SAR Duty site admins.                         |
| organization                        | association, parent, society                   | An association of teams, such as BCSARA, with its own space in SAR Duty.                                 |
| organization admin                  | org admin, association admin, administrator    | Someone a SAR Duty site admin lets into an organization's space. They see team totals, not people.       |
| organization settings               | settings (alone, in the menu), org settings    | An organization's settings: General, Organization admins, and Hours tags.                                |
| member logins                       | member portal, self-service, member access     | A team setting that lets current members log in to see their year, ID card, and letters.                 |
| activity                            | event, callout, mission, task, deployment      | Anything in D4H that members attend. There are three kinds.                                              |
| incident                            | callout, call-out, mission, search, task       | An activity responding to a call.                                                                        |
| exercise                            | training, practice, drill                      | An activity for training.                                                                                |
| event                               | meeting, function                              | An activity that is neither, such as a meeting. Never use "event" for activities in general.             |
| attendance                          | participation, roll call                       | Which members attended an activity, and for how long.                                                    |
| attended                            | present, participated                          | A member's state on an activity's attendance.                                                            |
| publish, published                  | locked, closed, finalized, issue               | Made final: an activity out of draft in D4H, or a letter or form PDF with an ID to verify.               |
| qualification                       | certification, cert, ticket, course, skill     | Something a member holds in D4H, such as a first aid course. It can expire.                              |
| award                               | held qualification, grant, cert                | One member's hold on a qualification, from its start to its expiry if any. A renewal is a new award.     |
| certificate                         | proof, card, qualification                     | Proof of a course, on paper, in a photo, or as a PDF. A team admin records it in D4H as an award.        |
| group                               | team, squad, list, role                        | A D4H group of members.                                                                                  |
| group rule                          | requirement, policy, criteria                  | One thing a member must meet to be in a group: in or not in groups or endorsements, or a standing.       |
| endorsement                         | clause, credential, rating, skill set          | A name and the qualifications that earn it, such as First Aid. Holding any one of them earns it.         |
| tax credit hours                    | SARVAC hours, SRVA hours, SRVTC hours          | Which hours an activity or chore counts for on a tax credit letter: primary, secondary, or none.         |
| primary hours, secondary hours      | main hours, other hours, type 1, type 2        | The two kinds of hours a tax credit letter lists, set by D4H hours tags.                                 |
| tax credit letter                   | TCL, tax letter, tax receipt, certificate      | The PDF letter a member gives the CRA. Say "letter" alone only after the full term on the same page.     |
| membership letter                   | proof of membership, letter of good standing   | The PDF letter that says a member is in good standing on the day it is published.                        |
| search and rescue volunteers amount | SARVAC credit, SRVTC, SRVA                     | CRA's name for what the letter supports, on line 31240. Write it lowercase, as CRA does.                 |
| category                            | kind, type                                     | D4H's grouping of items, such as Radio. Not an item's type, and not a chore category.                    |
| chore                               | task, job, duty, volunteer hours               | Time a member gives the team outside activities, such as fixing equipment.                               |
| chore category                      | chore type, chore kind                         | What a chore counts as, such as Equipment maintenance. It gets one D4H activity a month.                 |
| accepted, declined                  | approved, rejected, counted                    | A team admin's answer on a chore, certificate, or safety report. "Approved" is D4H's word.               |
| safety report                       | incident report, accident report, H&S report   | A report of an injury, an illness, loss, damage, or a near miss. D4H calls the module Health and Safety. |
| equipment                           | gear, assets, inventory                        | What a team owns and logs in D4H: vehicles, radios, supplies.                                            |
| item                                | asset, piece, unit                             | One piece of equipment in D4H. A truck is an item, and so is a drawer in it.                             |
| no location                         | the team, unassigned, unknown                  | Where an item is when it has no place, no member, and isn't inside an item. D4H says "Team".             |
| checklist                           | inspection, pre-trip form, template            | The lines a member answers for an item, such as Weekly truck check. A team admin adds it on Checks.      |
| check                               | inspection, run, walkaround                    | One run of a checklist on one item, by a member: OK, Problem, or Skip for each line.                     |
| problem                             | fault, defect, repair, issue                   | What a check found wrong on an item. It stays open until a team admin marks it fixed.                    |
| in service                          | operational, available (for an item)           | An item D4H marks operational. Its other statuses are Unserviceable, Lost, and Retired.                  |
| template                            | kit, preset, bundle, set                       | SAR Duty's named set of items, tags, and groups whose members it adds, applied to an activity.           |
| bundle                              | section, group, category, heading              | D4H's named group of one kind's fields, such as KMS Data on incidents. Never a template.                 |
| saved place                         | favourite, location, pin                       | A place a team named, with its address and pin. A D4H team's are its D4H location bookmarks.             |
| travel                              | mileage report, travel claim, trip log         | How each attended row got to an activity, and the km it counts. The activity's Travel page.              |
| ID card                             | member card, pass, badge, ID                   | A member's card in Apple Wallet or Google Wallet. Say "Wallet" only when naming where it lives.          |
| verify                              | check, validate, scan                          | Confirming an ID card, a letter, or a form is real.                                                      |
| access key                          | token, API key                                 | The D4H access key or Records access key. Alone when the page does not need to say which.                |
| D4H access key                      | token, API key, personal access token, PAT     | The key that lets SAR Duty read and change the team's D4H data.                                          |
| Records access key                  | token, API key                                 | The same for a team on SAR Duty Records. Records' own page for them is "API keys".                       |
| AI writing                          | AI assistant, copilot, generate, chat          | SAR Duty writing a report's query or a team's form when a team admin describes it. "AI" in the box.      |
| refresh                             | sync, update, import, pull, fetch              | Copying the team's data from D4H or SAR Duty Records into SAR Duty.                                      |
| send                                | apply, push, perform, make                     | Making changes in D4H or SAR Duty Records: "Send 3 changes". "Apply" is only for templates.              |
| whiteboard                          | notice board, bulletin board, announcements    | D4H's board of short notes for everyone on the team.                                                     |
| note                                | post (as a noun), message, announcement        | One item on the whiteboard: up to 140 characters, with an optional link.                                 |
| message (in an email)               | note, comment, personal note                   | A team admin's own words in a reminder or an update, up to 300 characters. Not a whiteboard note.        |
| update                              | announcement, notice, broadcast, news          | An email from a team admin to everyone on an activity, whatever their reply.                             |
| post                                | publish, share, add                            | Putting a note on the whiteboard.                                                                        |
| archive                             | take down, remove, hide                        | Taking a note off the whiteboard. It stays under Archived, and D4H or SAR Duty Records keeps it.         |
| delete (a note)                     | remove, erase                                  | Taking a note away for good, archived or not. Neither SAR Duty nor D4H keeps it.                         |
| Take attendance                     | sign-in, check-in, kiosk, door page            | The page where anyone logged in to the team scans members arriving at and leaving one activity.          |
| arrived, left                       | signed in, signed out, checked in, checked out | A member's scans. "Arriving" and "Leaving" are the modes on the scanner, Take attendance.                |
| check-in, checked in                | contact, follow-up, call log                   | A team admin's record that they reached a member. Never a scan: that is "arrived".                       |
| standing                            | status, availability, state                    | Active, Away, Retiring, Not a person, or Retired. "Status" is D4H's member status.                       |
| retired                             | departed, left the team, former, inactive      | A member no longer on the team: D4H retired them or no longer lists them. D4H's own word.                |
| retiring                            | departing, outgoing, on the way out            | In the team's Retiring group until D4H retires them, such as while items come back. Can't log in.        |
| not retired                         | current (as a filter)                          | The Standing filter's default: Active, Away, Retiring, and Not a person. All adds the retired.           |
| away period                         | LOA, absence                                   | Dated time a member is away from everything, with a short reason such as "Parental leave".               |
| on call                             | on duty, available, active                     | A member the team can call for an incident now. Members are, unless something says they're not.          |
| off call                            | off duty, unavailable, busy, away              | Not to be called for incidents for now. They can still come to exercises. Away is off call too.          |
| off call time                       | duty, unavailability, time off, leave          | When a member is off call, such as a night or a weekend. Whole weeks off everything: an away period.     |
| no-show                             | absentee, missing member, did not attend       | A member who signed up for an activity and did not arrive.                                               |
| signed up for                       | registered, going, coming, attending, RSVP     | A member's yes to an activity that hasn't started: Attending in D4H. Hours count once it starts.         |
| Enough at                           | minimum, target                                | How many signed up is enough for an activity. Short of it, it shows "4 more needed".                     |
| Full at                             | capacity, limit, maximum, spots, seats         | How many signed up makes an activity full. Members can still reply I'll be there.                        |
| full                                | at capacity, booked                            | An activity with Full at or more signed up. A grey badge, nothing to act on.                             |
| add (to an activity)                | invite, request                                | Putting a member on an activity, as No reply, so they can reply. SAR Duty emails nobody.                 |
| invitation                          | request                                        | What a member on an activity sees and replies to: Will you be there?                                     |
| ask for a reply                     | remind, send a reminder, nudge, chase          | A team admin emailing “Will you be there?” to members with no reply. To the member, a reminder.          |
| invitation reminder                 | nudge, ask, follow-up                          | The email a member gets when a team admin asks for a reply. Members turn them off.                       |
| reply                               | RSVP, response, answer                         | A member's answer to an invitation: "I'll be there" or "Can't make it".                                  |
| can't make it                       | absent, declined, can't go, not going          | A member's no to an activity that hasn't started: Absent in D4H.                                         |
| no reply                            | unconfirmed, pending, requested                | On an activity, with no answer yet: Requested in D4H.                                                    |
| absent                              | can't make it, missing                         | D4H's status for a member who did not come to an activity that has started.                              |
| log in, log out                     | sign in, sign out, login (as a verb), logon    | Starting and ending a session. "Log in" is the verb and the button.                                      |
| sign up                             | register, create account, signup (as a verb)   | Making a new account.                                                                                    |
| email                               | e-mail, mail, email address (as a label)       | The label is "Email".                                                                                    |
| time zone                           | timezone, TZ                                   | Two words in text and labels.                                                                            |
| latitude, longitude                 | lat, lng, long, coordinates                    | Spelled out in labels.                                                                                   |
| km                                  | KMs, kms, kilometres                           | Distances, after a number with a space: "42 km".                                                         |
| select                              | click, tap, press, choose, pick                | What the reader does to a button, link, or option.                                                       |
| check, uncheck                      | tick, select, mark                             | What the reader does to a check box: "Check members". The rows are then "the checked".                   |

## Words to avoid

| Avoid                                                        | Write                                    |
| ------------------------------------------------------------ | ---------------------------------------- |
| click, tap, hit, press                                       | select                                   |
| submit                                                       | the specific action: save, send, create  |
| invalid, error, failed                                       | what is wrong and how to fix it          |
| please, kindly, sorry, oops                                  | nothing                                  |
| simply, just, easily, quickly                                | nothing                                  |
| successfully                                                 | nothing                                  |
| utilize, leverage                                            | use                                      |
| in order to                                                  | to                                       |
| prior to, subsequent to                                      | before, after                            |
| ensure                                                       | make sure                                |
| via                                                          | through, by, with                        |
| e.g., i.e., etc.                                             | for example, that is, or list everything |
| and/or                                                       | or                                       |
| sync                                                         | refresh                                  |
| N/A                                                          | "None", or leave the cell empty          |
| in D4H, from D4H, to D4H (when the reader need not go there) | nothing: say what changed                |

## Checklist

Before committing text a person will read, check each line:

- [ ] The result or action comes first.
- [ ] No sentence is over 20 words in an instruction, warning, or error, or over 25
      elsewhere.
- [ ] Every term matches [the glossary](#glossary), and nothing from its "Not" column is
      used.
- [ ] Nothing from [words to avoid](#words-to-avoid) is used.
- [ ] Negatives are in full in instructions, warnings, and errors: "cannot", "do not".
- [ ] Headings, titles, buttons, labels, and tabs are in sentence case.
- [ ] Buttons are a verb and an object, except words the reader says, and never a name
      someone typed. Links make sense on their own.
- [ ] Nothing says where a thing sits on the page.
- [ ] Invitations and attendance use [their words](#invitations-and-attendance), switching
      when the activity starts.
- [ ] Errors say how to fix the problem and match the error summary.
- [ ] A button that waits on something slow says what it is doing while it waits.
- [ ] Numbers are digits. Every date, time, duration, count of days, and distance comes
      from a `Service.Format` function.
- [ ] Text people read uses Canadian spelling. Code uses US spelling.
- [ ] D4H or SAR Duty Records is named only where the reader must go there or where it
      refused or did not answer, and the name comes from the team.
