# Photos

A member's photo is on their ID card, and a checker compares it with the person holding
the card ([member-cards.md](member-cards.md#a-photo-before-a-card)). D4H's web app was
the only way to set one. Photos (#1028) lets a team admin add or change any member's
photo in SAR Duty, on a D4H team and on a Records team. A member adds their own, and a
team admin checks it first (#1029). A team admin asks a member for one by email (#1030).
[Clean up](#clean-up) removes the background and centres the face (#1031), once its
function exists: until then it is off, and a stand-in runs in dev. These are parts 1 to
4 of the photos stack (#1023).

## The switch

`teams.photos_enabled`, off on a new team, set on the Features tab through
`SetTeamFeature`. `Team.photos?/1` is the one test. It needs no member logins. With it
off the two pages are not found, and nothing links to them. Coast Range SAR has it on,
so a Try a demo visitor adds their own photo.

## The pages

- **Photos**, `/teams/:subdomain/photos`, one page for everyone
  ([navigation.md](navigation.md#where-a-feature-goes)). A team admin sees every
  counted, current member (`Member.get_all_counted/2`) A to Z, with Members, Waiting,
  and No photo counts that filter. A member sees only [their own](#a-members-own-photo).
  It is the last link of the side navigation's first section and never moves.
- **Change photo**, `/teams/:subdomain/members/:id/photo`
  ([Web.MemberPhotoFormLive](../lib/web/live/member_photo_form_live.ex)), a team admin's,
  on every team, Photos on or off: from the member's Actions, their ID Card tab
  (`?from=card`), and a Photos tile (`?from=photos`). Saving and Cancel go back there.
  ([members.md](members.md#changing-a-members-photo)).
- **Add a photo**, `/teams/:subdomain/photos/members/new`, the same page: a member's own,
  always theirs whatever the URL says, or a team admin's with a Member box. A member's
  photo is under `/photos/members`, which leaves `/photos/:id` for an activity's.
- **Check a photo**, `/teams/:subdomain/photos/members/:id`, for team admins: a photo a
  member added.

Change photo, Add a photo, and Check a photo share one layout, Check a certificate's: the
photo on the left, in the same 26rem square, with its tools in a list under it, and a
panel on the right. Before a photo is in, the square is a box that takes one dropped,
pasted, or picked, and the panel holds the photo on the ID card now (Download original
photo, Remove photo) and the guide; on a phone the guide comes first and the box is Take
a photo and Select a photo. After, the panel holds the square as the card will show it
and Save photo. The email's link (#1030) is the same page on the narrow layout, one
column.

## Who has a photo

Photos never asks the team's records who has one. It reads `members.has_photo`
([CheckMemberPhoto](../lib/app/operation/check_member_photo.ex)), which the night's
refresh checks for a team with ID cards or Photos on, and which turning Photos on checks
at once, behind a spinner on the switch. A member without one shows their initials and
asks for nothing.

A member with one loads `/members/:id/image`, lazily, as the tile scrolls into view. The
route answers `private, max-age=3600`, so a team of 85 calls the team's records at most
once an hour for each browser, not on each visit.
[Web.MemberPhoto](../lib/web/member_photo.ex) builds the path, with
`members.photo_changed_at` as `?v=`: when SAR Duty last set or removed the photo. So a
photo just saved shows at once, past the cached one. A photo changed in D4H's web app
shows within the hour.

## From the phone to the team's records

1. **Pick.** Take a photo and Select a photo open one file input; Take a photo sets
   `capture="user"` first (`PhotoPick` in
   [photo_place.js](../assets/js/photo_place.js)). On a computer the box also takes a
   photo dropped on it or pasted. Images only, up to 10 MB. Once a photo is in, Take
   another photo and Select another photo, or a photo dropped on it, replace it the same
   way.
2. **Read.** The photo uploads at once.
   [Service.MemberPhoto.prepare/1](../lib/service/member_photo.ex) reads it the way a
   certificate's photo is read (`Service.Image.jpeg/2`): HEIC too, turned the way the
   camera held it, up to 3200 px, with no metadata. The page shows that copy, since a
   browser cannot show every photo a phone takes. It lives in the page's memory until it
   saves: SAR Duty keeps no photo a team admin adds. A page that reconnects starts again
   from the guide.
3. **Place.** The `PhotoPlace` hook moves the copy under the oval: drag, pinch, the
   wheel, the Zoom slider, Rotate Left and Right in quarter turns, and the arrow keys.
   Each tool is a row under the square (`Web.MemberPhoto.place/1`); one to come, such as
   Clean up's switch, is a row under them. No Reset: the slider and the other Rotate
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
(#1029). On a team with member logins and Photos on, a member's Photos shows **Your
photo**: the photo, or "You have no photo yet.", where it stands, and Add a photo or
Change photo. A team admin who is also a member sees the team's views, and their own Add
a photo needs no check.

- **It waits.** [AddOwnPhoto](../lib/app/operation/add_own_photo.ex) makes a
  `member_photos` row, [MemberPhoto](../lib/app/model/member_photo.ex): Waiting, with
  where the member placed it (`turns`, `x`, `y`, `side`). The photo as taken, the 3200 px
  copy from step 2, is a `member_photo_files` row, kept the way a certificate's file
  is. Nothing reaches the team's records, and the ID card keeps its photo: while one
  waits, On your ID card now shows it. A new photo replaces a waiting one.
- **A team admin checks it.** Photos counts them under Waiting, oldest first, and badges
  the member in the grid, New photo waiting. Needs attention has one row, "1 photo
  waiting", that opens Waiting. Only a counted, current member's count
  (`MemberPhoto.get_waiting/2`), so a retiring member's does not. The check page shows
  the square where the member placed it, with step 3's tools, so the team admin fixes
  the framing rather than declining for it. Compare shows the photo as taken and the
  one on the card now.
- **Accept photo** ([AcceptMemberPhoto](../lib/app/operation/accept_member_photo.ex))
  cuts the square as it is placed now and sends it through SetMemberPhoto, as step 4
  does. A refusal leaves the photo waiting and says why (`D4H.error_text/2`).
- **Decline photo** ([DeclineMemberPhoto](../lib/app/operation/decline_member_photo.ex))
  takes an optional message, up to 300 characters, and no reason from a list: the real
  reason is rarely on one, and few photos get declined (#1028). It asks the member for
  another (`AskForPhoto.ask_after_decline/5`): their ask, marked `declined`, emails
  "Coast Range SAR needs another photo for your ID card", who checked it, the message,
  and Add another photo, a link with no login. So a member who added it from an email's
  link hears too. One with no email gets no ask. The member's Dashboard says "Your photo
  was declined" under For you to do, with the message as "Alex Chen: “…”", once, not
  beside the ask; Photos and Add a photo show it too. It goes when they add another, or
  when a team admin sets their photo (`MemberPhoto.declined_for_member/1`).
- **Next.** Accept and Decline open the next photo waiting, oldest first, or Waiting
  when none is left.
- **What is kept.** The file is deleted when the photo is accepted or declined. The row
  stays, with who decided, when, and their message. While it waits,
  `/photos/members/:id/file` serves it to team admins and to its own member only:
  `?shape=placed` is the square the member placed, and without it the photo as taken.
- **One at a time.** The member adding another, an accept, and a decline take one lock
  for the member (`MemberPhoto.locked/2`), so an accept that is sending never loses the
  photo under it.

## Asking for a photo

A team admin asks a member for a photo, or everyone with no photo at once (#1030). SAR
Duty asks nobody by itself and sends no reminders: a team admin asks again.

- **The page.** Ask for a photo, `/teams/:subdomain/photos/members/ask`, the Email
  members pattern (/styles/email-members): Members without a photo, a check box each with
  Select all and when each was last asked; an optional message of up to 300 characters;
  What they get, the email as the first member checked gets it; and one send, "Ask 3
  members". `?member=<id>` asks that member, checked, from their ID Card tab, or Actions
  when they have a photo: for a first photo, a new one, or again. Without it, Ask for
  photos on Photos lists every counted, current member with no photo. A member with no
  email is a row with no check box, saying why; one retiring or not a person is not
  listed.
- **Asked lately.** A member asked in the last 7 days starts unchecked, and a line under
  the table says who, named up to 3, then counted. Checking them anyway is an exception:
  the confirm says who was asked lately on its own line and waits on "I know members
  asked in the last 7 days should not be asked again. I'm making an exception."
  (/styles/confirm-dialog#exception, `send_confirm/4`). From 10 members it takes the place
  of the box that names the count.
- **Who is asked** is [AskForPhoto.plan/5](../lib/app/operation/ask_for_photo.ex), pure:
  the rows, why a row cannot be asked, and which start checked. Sending makes the plan
  again and asks only the checked rows it can (`call/6`).
- **The ask** is a `photo_asks` row, [PhotoAsk](../lib/app/model/photo_ask.ex): who
  asked, when, and the message. A member has one open ask. Asking again moves its date
  and sends another email.
- **It closes** when the member's photo is added: by them (AddOwnPhoto), by a team admin
  (SetMemberPhoto), or in the team's records, when the night's check finds a photo where
  there was none (CheckMemberPhoto). A decline opens it again, by email, as
  [above](#a-members-own-photo).
- **The email** is one `SendPhotoAskWorker` job per ask, queued in the ask's
  transaction, with the ask's id as its args. It comes from SAR Duty, and a reply goes to
  the team admin who asked, under the team's name. A send that fails every try marks the
  ask, and the member's ID Card tab says "The email did not send. Ask again."
- **The link** is `/photos/:token` ([Web.PhotoAskLinks](../lib/web/photo_ask_links.ex)),
  a signed token naming the ask. It opens Add a photo for that member with no login, on
  a team with member logins off too, and nothing else. It works for 30 days from its
  email, and only while the ask is open, so once. After that it says "This link no
  longer works".
- **What people see.** The member's Dashboard has "Add a photo for your ID card" under
  For you to do, with who asked and their message. Their ID Card tab says who asked and
  when, so two team admins do not both ask. Photos shows "Asked Nov 9" under the member
  in place of Add a photo and Ask for a photo.

## Clean up

Clean up removes a photo's background and centres the face (#1031). It will run on a
function in Calgary that does not exist yet, so it is **off in production**, and with it
off no page mentions it: everything above is how Photos works today.
[App.Adapter.CleanUp](../lib/app/adapter/clean_up.ex) is the only module that will know
the function. Its modes, and the variable that turns the stand-in on in dev, are in
[external-services.md](external-services.md#clean-up). `CleanUpPhoto.available?/0` is
the one test pages ask.

While Clean up is available:

- **The guide** takes any background: the plain wall rule becomes "Any background. SAR
  Duty removes it.", the Busy background example goes, and a line under the buttons says
  what Clean up does. The email that asks for a photo says any background works.
- **It runs by itself** on the photo picked, after step 2, in `start_async`, since the
  person waits for it ([jobs.md](jobs.md#job-or-inline)). The page says "Cleaning up…".
  [CleanUpPhoto](../lib/app/operation/clean_up_photo.ex) asks the adapter, which gives
  up after 30 seconds.
- **The result arrives placed.** `Service.MemberPhoto.face_placement/2`, pure, starts the
  square where it puts the face the function found in the oval. Step 3's tools still
  work.
- **The Clean up switch** is on. Off shows the photo as taken, placed by hand. Each side
  starts from its own place, and saving sends the one the switch shows.
- **SAR Duty warns, and never blocks** (`CleanUpPhoto.warnings/2`, pure): more than 1
  face, no face, or a dark photo. With a warning, the buttons that pick another photo
  lead, and Add photo still works: a team admin decides, not SAR Duty. Sunglasses and hats get
  no warning, since SAR Duty cannot tell for sure.
- **Dark** is `Service.MemberPhoto.dark?/1`, pure, worked out in the app: the photo as
  taken averages under a fifth of full brightness. It measures the whole photo, never
  the face alone, so it says nothing about skin or hair.
- **When it does not answer**, an error or 30 seconds, a toast says "Clean up did not
  answer. Place your photo yourself." and the page goes on as with Clean up off.
- **A waiting photo keeps both**: `member_photo_files.cleaned_bytes` beside the photo as
  taken, its size on the row, and `member_photos.clean_up`, whether the switch was on,
  which says which photo `x`, `y`, and `side` are on. `?shape=cleaned` serves the
  cleaned-up photo, and `?shape=placed` cuts the square from the one the switch showed.
  A team admin's own Add a photo waits for nobody, so it keeps neither.
- **Check a photo** gets the switch, where the member left it, for a photo with a
  cleaned-up copy. The photo the member placed starts where they placed it, and the other
  from the middle square. Accept photo sends what the switch shows.

The stand-in cuts the photo to a centred square and reports 1 face, where the oval is,
so dev shows every step but removes no background. A test gives it another answer
through `App.CleanUpStandIn`, to try each warning, an error, and a timeout.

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
