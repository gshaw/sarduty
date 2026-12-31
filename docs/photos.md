# Photos

A member's photo is on their ID card, and a checker compares it with the person holding
the card ([member-cards.md](member-cards.md#a-photo-before-a-card)). D4H's web app was
the only way to set one. Member photos (#1028) lets a team admin add or change any
member's photo in SAR Duty, on a D4H team and on a Records team. A member adds their
own, and a team admin checks it first (#1029). A team admin asks a member for one by
email (#1030). [Clean up](#clean-up) removes the background, levels the eyes, and
frames the face (#1031, #1181), through Gerry's headshot service. It is on in
production since 2026-12-12, and a stand-in runs in dev.
These are parts 1 to 4 of the photos stack (#1023).

Member photos has no page of its own, and no link in the side navigation. A member's
photo lives where their ID card does: a team admin's on the member's ID card tab, and a
member's own on Your membership. Who has none, and the ask for everyone, are on the
Features tab under the switch. Members says nothing about photos: an action on only some
of its tabs would be a new kind of page (#1037).

## The switch

`teams.member_photos_enabled`, off on a new team, set on the Features tab as Member
photos, through `SetTeamFeature`. `Team.member_photos?/1` is the one test. It needs no
member logins. With it off, a member's own Change photo is not found, the email's link
no longer works, and nobody is asked. Coast Range SAR has it on, so a Try a demo visitor
adds their own photo.

It needs no ID cards either. A team with ID cards off has no card to promise, so Change
photo, the emails, the Dashboard, Your membership, and the ID card tab say photo there,
never ID card: "Coast Range SAR needs a photo of you", "It becomes your photo once they
accept it."

## The pages

- **A member's ID card tab**, `/teams/:subdomain/members/:id/card`, for team admins,
  is the photo's home: Add a photo for a member with none, Ask for a photo, and the
  [photo that waits](#a-members-own-photo). While one waits, the tab's name carries a
  count on every tab of the member's page (`MemberSidebar.photo_waiting?/2`). The tab
  is there with ID cards off too.
- **Change photo**, `/teams/:subdomain/members/:id/photo`
  ([Web.MemberPhotoLive](../lib/web/live/member_photo_live.ex)), a team admin's, on
  every team, Member photos on or off: from the member's Actions and their ID card tab
  (`?from=card`). Saving and Cancel go back there
  ([members.md](members.md#changing-a-members-photo)). With `&waiting=1` it opens the
  photo the member added: [Fix the framing](#a-members-own-photo).
- **A member's own Change photo**, `/teams/:subdomain/me/photo`
  ([Web.MePhotoLive](../lib/web/live/me_photo_live.ex)), the same page, from the ID
  card section of Your membership. It is always the photo of the person logged in.
- **The Features tab**, under the Member photos switch: how many members have no photo,
  who of them was asked, who cannot be asked, a link to the Members without a photo
  report (on a team with ID cards on, which it needs), and Ask 2 members for a photo.
  See [Asking for a photo](#asking-for-a-photo).

The three Change photo pages are one LiveView,
[Web.MemberPhotoFormLive](../lib/web/live/member_photo_form_live.ex), with Check a
certificate's layout: the photo on the left, in a 26rem square, with its tools in a
list under it, and a panel on the right. Before a photo is in, the square is a box that
takes one dropped, pasted, or picked, and the panel holds the photo on the ID card now
(Download original photo, Clean up this photo, Remove photo) and the guide; on a phone the guide comes first
and the box is Take a photo and Select a photo. After, the panel holds the square as
the card will show it and Save photo. The email's link (#1030) is the same page on the
narrow layout, one column.

## Who has a photo

Nothing asks the team's records who has a photo as a list loads. Pages read
`members.has_photo`
([CheckMemberPhoto](../lib/app/operation/check_member_photo.ex)), which the photo check
keeps current for a team with ID cards or Member photos on (#110). It runs after every
10-minute sync that works and the night's refresh: one list of every member's profile
photo document, with its `updatedAt`, and one listing of the copies in the file store.
It fetches a photo only when its `updatedAt` moved or it has no copy, and clears a member
who is off the list. Turning ID cards or Member photos on runs it first, behind a spinner
on the Member photos switch. No photo, for the Features tab's ask and the member's
Dashboard, is `has_photo` false and no photo waiting: one that waits counts as added.

A member with one loads `/members/:id/image`. On a team that keeps copies, it answers
from SAR Duty's copy, the page's square in the file store (`photo-copy`,
[files.md](files.md)), with no call to the team's records; a member with no copy yet is
fetched once and copied. On any other team it fetches from the team's records each time.
The route answers `private, max-age=3600`.
[Web.MemberPhoto](../lib/web/member_photo.ex) builds the path, with
`members.photo_changed_at` as `?v=`: the photo's `updatedAt` in the team's records, or
when SAR Duty set or removed it. So a photo just saved shows at once, past the cached one,
and a photo changed in D4H's web app shows after the next sync. A copy's key carries the
same time, so a new photo is a new key; the check deletes the old ones. A nightly job,
`DeletePhotoCopiesWorker`, deletes the copies of every team with both off.

Every write to a member's photo row, the check's, the live check's, and Change photo's,
runs under the member's photo lock (`CheckMemberPhoto.lock/2`) and reads the row again
first, so a photo set while a check runs is never undone. The full-size original
(`/image/original`) still passes through from the team's records.

## From the phone to the team's records

1. **Pick.** Select a photo opens the file input. Take a photo on a phone, a coarse
   pointer, opens the same input with `capture="user"`, so the phone opens its front
   camera. On a computer, a fine pointer, which ignores `capture`, it opens the front
   camera in the page behind the oval (`getUserMedia`), mirrored while it shows, and
   uploads the frame as taken, not mirrored, as a JPEG (`PhotoPick` in
   [photo_place.js](../assets/js/photo_place.js)). No camera, or no permission: a toast,
   and the file picker. On a computer the box also takes a photo dropped on it or
   pasted. Images only, up to 10 MB. Once a photo is in, Take another photo and Select
   another photo, or a photo dropped on it, replace it the same way.
2. **Read.** The photo uploads at once.
   [Service.MemberPhoto.prepare/1](../lib/service/member_photo.ex) reads it the way a
   certificate's photo is read (`Service.Image.jpeg/2`): HEIC too, turned the way the
   camera held it, up to 3200 px, with no metadata. The page shows that copy, since a
   browser cannot show every photo a phone takes. It lives in the page's memory until it
   saves: SAR Duty keeps no photo a team admin adds. A page that reconnects starts again
   from the guide.
3. **Place.** The `PhotoPlace` hook moves the copy under the oval: drag, pinch, the
   wheel, the Zoom slider, Rotate Left and Right in quarter turns, and the arrow keys.
   Each tool is a row under the square (`Web.MemberPhoto.place/1`), and Clean up's
   switch is a row under them. A cleaned-up photo skips this step: it is finished. No Reset: the slider and the other Rotate
   button undo a change. The panel's preview follows the square. The oval is
   an ellipse centred 50% across and 40% down the square, 42% wide and 52% tall. The hook
   fills hidden fields with the quarter turns and the square: its centre as shares of the
   turned photo's width and height, and its side as a share of the shorter side.
4. **Save.** `MemberPhoto.crop/3`, pure, turns those into pixels and keeps the square
   inside the photo, whatever was sent. `place/3` turns, cuts, and shrinks to 2400 × 2400
   as a JPEG. A square under 2400 px keeps its size.
   [SetMemberPhoto](../lib/app/operation/set_member_photo.ex) sends it as one
   `:set_member_photo` change set row, sets `has_photo`, and refreshes the member's ID
   card.

## A member's own photo

As Brad asks in #1023, a member never changes their own photo without a team admin
(#1029). On a team with member logins and Member photos on, the ID card section of Your
membership has Change photo, or Add a photo, and says where their photo stands: one
that waits, shown small; a decline, with its message; a team admin's ask; or none yet.
With ID cards off the section is Photo. A team admin who is also a member checks
photos, so their own waits for nobody.

- **It waits.** [AddOwnPhoto](../lib/app/operation/add_own_photo.ex) makes a
  `member_photos` row, [MemberPhoto](../lib/app/model/member_photo.ex): Waiting, with
  where the member placed it (`turns`, `x`, `y`, `side`). The photo as taken, the 3200 px
  copy from step 2, goes in the file store under the row's `files_token`, as
  `taken.jpg` ([files.md](files.md)). Nothing reaches the team's records, and the ID
  card keeps its photo. A new photo replaces a waiting one, files and all.
- **A team admin checks it on the member's ID card tab.** A banner, A new photo is
  waiting, shows it as the member placed it beside the one on the card now, with who
  added it and when. Needs attention has one row. One photo names its member and opens
  their ID card tab; more open the built-in report Members with a photo waiting, whose
  names link to each one's ID card tab (`format name as card`). The row counts the
  report's rows (`Report.ids/4`), so the two agree: only a counted, current member's,
  so a retiring member's does not.
- **Accept photo** ([AcceptMemberPhoto](../lib/app/operation/accept_member_photo.ex))
  cuts the square where the member placed it, or takes the whole of a cleaned-up photo,
  and sends it through SetMemberPhoto, as step 4 does. A refusal leaves the photo waiting and says why (`D4H.error_text/2`). So
  does a store that does not give the file: the team admin is told to try again, here
  and in Fix the framing.
- **Fix the framing** opens the waiting photo in Change photo (`&waiting=1`), where the
  member placed it, with step 3's tools, so a team admin moves it rather than declining
  for it. A photo the member sent cleaned up has none: it is finished. Its button is Accept photo, and saving accepts it as placed now. No other
  photo can be picked there.
- **Decline photo** ([DeclineMemberPhoto](../lib/app/operation/decline_member_photo.ex))
  asks first, in a confirm that takes an optional message, up to 300 characters, and no
  reason from a list: the real reason is rarely on one, and few photos get declined
  (#1028). It asks the member for another (`AskForPhoto.ask_after_decline/5`): their
  ask, marked `declined`, emails "Coast Range SAR needs another photo for your ID
  card", who checked it, the message, and Add another photo, a link with no login. So a
  member who added it from an email's link hears too. One the plan cannot ask gets no
  ask, and the confirm says so: no email, retiring, retired, or not a person.
  The member's Dashboard says "Your photo was declined" under For you to do, with the
  message as "Alex Chen: “…”", once, not beside the ask; Your membership and Change
  photo show it too. It goes when they add another, or when a team admin sets their
  photo (`MemberPhoto.declined_for_member/1`).
- **What is kept.** The files are deleted when the photo is accepted or declined, and
  with the team, once no snapshot can restore it ([files.md](files.md)). The row stays,
  with who decided, when, and their message. While it waits,
  `/members/:id/photo/waiting` serves it to team admins and to its own member only:
  `?shape=placed` is the square the member placed, and without it the photo as taken.
- **One at a time.** The member adding another, an accept, and a decline take one lock
  for the member (`MemberPhoto.locked/2`), so an accept that is sending never loses the
  photo under it. One decided in another tab says so, and the banner goes.

## Asking for a photo

A team admin asks a member for a photo, or everyone with no photo at once (#1030).
SAR Duty asks nobody by itself and sends no reminders: a team admin asks again. Needs
attention has no row for members with no photo: a team may never get everyone's, so it
would never go.

- **Ask for a photo is a confirm**, with no page and no message to write: "Ask Riley
  Okafor for a photo? Riley gets an email with a link to add one. No login needed." The
  button is on the member's ID card tab, for a first photo or a new one.
- **Everyone at once is on the Features tab**, under the Member photos switch: "3
  members have no photo. Riley Okafor was asked 4 days ago.", the report's link, and
  Ask 2 members for a photo. It asks each counted, current member with no photo, none
  waiting, and no ask open or made in the last 7 days (`AskForPhoto.load_missing/2`, `ask_missing/4`). Its
  confirm names up to 3, counts past that, and says who it leaves out
  (/styles/confirm-dialog#many). A member asked already is left out, so it has no 7-day
  check box; asking them again is on their ID card tab. Asking makes the plan again and
  asks only who the confirm named. The line and the button go once nobody is left to
  ask.
- **Who is asked** is [AskForPhoto.plan/4](../lib/app/operation/ask_for_photo.ex),
  pure: a row for each member, and why one cannot be asked. A member with no email is
  not, and the page says why; nobody asks one who is retiring, retired, or not a
  person. Asking makes the plan again from the ids, and asks only who it can
  (`call/5`). A decline's ask and the job that sends an email go by the same rule.
- **Asked lately.** On the ID card tab, asking a member asked in the last 7 days is an
  exception, whether they answered that ask or not: the confirm says when on its own
  line and waits on "I know members asked in the last 7 days should not be asked again.
  I'm making an exception." (/styles/confirm-dialog#exception, `send_confirm/4`).
  [Web.PhotoAsk](../lib/web/photo_ask.ex) builds both pages' words. The tab tells
  `call/5` whether its confirm said so. When someone else asked the member since the
  tab opened, nobody is asked: the tab says who, plans again, and its confirm waits on
  the box.
- **The ask** is a `photo_asks` row, [PhotoAsk](../lib/app/model/photo_ask.ex): who
  asked and when. A member has one open ask. Asking again moves its date and sends
  another email. Its `message` is a decline's own words, and nil for an ask.
- **It closes** when the member's photo is added: by them (AddOwnPhoto), by a team admin
  (SetMemberPhoto), or in the team's records, when the night's check finds a photo where
  there was none (CheckMemberPhoto). A decline opens it again, by email, as
  [above](#a-members-own-photo).
- **The email** is one `SendPhotoAskWorker` job per ask, queued in the ask's
  transaction, with the ask's id as its args. It comes from SAR Duty, says who asked,
  and a reply goes to them, under the team's name. A send that fails every try marks
  the ask, and the member's ID card tab says "The email did not send. Ask again." A
  member who can no longer be asked when the job runs gets no email, and the tab says
  "The email did not send."
- **The link** is `/photos/:token` ([Web.PhotoAskLinks](../lib/web/photo_ask_links.ex)),
  a signed token naming the ask. It opens Add a photo for that member with no login, on
  a team with member logins off too, and nothing else. It works for 30 days from its
  email, and only while the ask is open, so once. After that it says "This link no
  longer works".
- **What people see.** The member's Dashboard has "Add a photo for your ID card" under
  For you to do, with who asked, and Your membership says so too. With no ask and no
  decline, a member with no photo and none waiting has "Add your photo" there instead,
  while Member photos is on: no ask is needed. Their ID card tab
  says who asked and when, so two team admins do not both ask.

## Clean up

Clean up turns a photo into a finished ID photo: the background removed, the eyes level,
and the face framed in a square (#1031, #1181). Gerry's headshot service on Cloudflare
does all of it and keeps nothing.
It is **on in production** since 2026-12-12. With it off, as on a checkout with no
service, no page mentions it.
[App.Adapter.CleanUp](../lib/app/adapter/clean_up.ex) is the only module that knows the
service. Its modes, and the variables that turn it on, are in
[external-services.md](external-services.md#clean-up). `CleanUpPhoto.available?/0` is
the one test pages ask.

While Clean up is available:

- **The guide** takes any background: the plain wall rule becomes "Any background. SAR
  Duty removes it.", the Busy background example goes, and a line under the buttons says
  what Clean up does. The email that asks for a photo says any background works.
- **It runs by itself** on the photo picked, after step 2, in `start_async`, since the
  person waits for it ([jobs.md](jobs.md#job-or-inline)). The photo shows faded where it will go, under "Cleaning up…" (`<.busy_photo>`), and the tips hide until it is done.
  [CleanUpPhoto](../lib/app/operation/clean_up_photo.ex) asks the adapter, which gives
  up after 30 seconds.
- **Clean up this photo** cleans up the photo a member already has. A team admin's
  Change photo has it beside Download original photo, for a member with a photo. It
  takes the photo as the team's records keep it (`LoadImage.original_photo/1`, which
  Download original photo serves too) and goes on as with one just picked: Cleaning
  up…, then the result, and Save photo saves it. A member's own page has neither.
- **The result is final** (#1181). The square shows the cleaned-up photo as it is, with
  no oval, no Zoom or Rotate, and nothing to drag, and says "Cleaned up and ready."
  unless there is a warning.
  Saving sends the whole square. `Service.MemberPhoto.placed_on/2`, pure, is the rule:
  whatever square a form or a row names, a cleaned-up photo goes whole.
- **The Clean up switch** is on. Off shows the photo as taken, with the oval and step
  3's tools, from the middle square. Saving sends the one the switch shows.
- **SAR Duty warns, and never blocks** (`CleanUpPhoto.warnings/2`, pure): more than 1
  face, no face, or a dark photo. They go in one warning banner over the photo, titled
  "No face found", "2 faces found", or "Too dark", or "Check this photo" for more than
  one. With a warning, the buttons that pick another photo lead, and Add photo still works: a team admin decides, not SAR Duty. Sunglasses and hats get
  no warning, since SAR Duty cannot tell for sure.
- **Dark** is `Service.MemberPhoto.dark?/1`, pure, worked out in the app: the photo as
  taken averages under a fifth of full brightness. It measures the whole photo, never
  the face alone, so it says nothing about skin or hair.
- **When it does not answer**, an error or 30 seconds, a toast says "Clean up did not
  answer. Place your photo yourself." and the page goes on as with Clean up off.
- **A waiting photo keeps both**: `cleaned.jpg` in the store beside the photo as
  taken, its size on the row, and `member_photos.clean_up`, whether the switch was on,
  which says which photo the member sent. `x`, `y`, and `side` are on the photo as
  taken, and the middle square for a cleaned-up one. `?shape=cleaned` serves the
  cleaned-up photo, and `?shape=placed` cuts the square from the one the switch showed.
  A team admin's own Add a photo waits for nobody, so it keeps neither.
- **Nothing re-frames a cleaned-up photo.** The ID card tab offers no Fix the framing for
  one the member sent cleaned up, and Accept photo sends it whole. A member who turned
  the switch off keeps Fix the framing, which gets the switch too: the photo as taken
  starts where they placed it, and the cleaned-up one shows as it is.

The stand-in cuts the photo to a centred square and reports 1 face, so dev shows every
step but removes no background. A test gives it another answer
through `App.CleanUpStandIn`, to try each warning, an error, and a timeout.

### How Clean up works

The headshot service, [gshaw/headshot](https://github.com/gshaw/headshot) at
headshot.gshaw.ca, is a Cloudflare Worker and Cloudflare Images. SAR Duty posts it the
photo and gets back the headshot, how many faces the photo as taken has, and where the
largest face is. Its numbers come from tests on 109 real member photos (#1181):

1. **Find the faces** with YuNet, OpenCV's face detector. A face under 35% of the
   largest one's width doesn't count: a poster, or someone far behind. The count is what
   the warnings use.
2. **Level the eyes.** It turns the photo by the angle between the eyes, only between 1°
   and 30°, and crops off the bottom corners the turn leaves, so none cuts into the
   shoulders. The other corners turn grey with the backdrop.
3. **Cut the person out** with Cloudflare Images.
4. **Put them on grey,** as taken, `#E0E0E0`, for every team. White loses pale skin and
   light hair; a cool grey prints unevenly.
5. **Frame the ID photo**: a 1024 px square with the eyes about a third of the way
   down, and no grey bar under the shoulders. It skips the eye-levelling turn when the
   turn would crop too much. SAR Duty uses the square as it is.

What it still gets wrong is a team admin's to catch: a frame baked into the photo, or
gear beside the person outdoors. A close head shot stays as big as the photo allows.
There is no light or colour fix: one was tried, and on 109 real photos the plain
cut-out looked better every time. A dark photo gets its warning instead.

## Sending it

`D4H.set_member_photo/3` branches on the context's host. D4H's form goes only to a D4H
region. Any other host speaks Records' API, so the Records repo's `bin/check-sarduty`,
which runs this adapter against a throwaway Records, still checks the `PUT`.

- **Records:** `PUT /members/:id/image`, as before.
- **D4H:** `POST /documents`, multipart, with `title: "Photo"`,
  `targetResourceType: "Member"`, `targetResourceId`, `profile: "true"`, and the JPEG.
  D4H's spec (7.6.1) says of `profile`: "Whether this document is the profile image".
  Tried live on 2026-11-12: the member's image is the new photo at once. D4H keeps the
  old profile document as a plain attachment, so the adapter lists the member's profile
  documents first and deletes them once the new one is in.

Removing a photo works on both: Records takes a `DELETE` on the image, and on D4H the
adapter deletes the member's profile documents, which leaves no photo. A refusal
reaches the team admin as `D4H.error_text/2`, and the photo stays on the page to send
again.
