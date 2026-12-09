# Photos

A member's photo is on their ID card, and a checker compares it with the person holding
the card ([member-cards.md](member-cards.md#a-photo-before-a-card)). D4H's web app was
the only way to set one. Member photos (#1028) lets a team admin add or change any
member's photo in SAR Duty, on a D4H team and on a Records team. A member adds their
own, and a team admin checks it first (#1029). A team admin asks a member for one by
email (#1030). [Clean up](#clean-up) removes the background and centres the face
(#1031), once its function exists: until then it is off, and a stand-in runs in dev.
These are parts 1 to 4 of the photos stack (#1023). An activity's photos are
[Activity photos](#activity-photos) (#1032), a feature of their own.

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
adds their own photo. [Activity photos](#activity-photos) has its own switch.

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
(Download original photo, Remove photo) and the guide; on a phone the guide comes first
and the box is Take a photo and Select a photo. After, the panel holds the square as
the card will show it and Save photo. The email's link (#1030) is the same page on the
narrow layout, one column.

## Who has a photo

Nothing asks the team's records who has a photo as a list loads. Pages read
`members.has_photo`
([CheckMemberPhoto](../lib/app/operation/check_member_photo.ex)), which the night's
refresh checks for a team with ID cards or Member photos on, and which turning Member
photos on checks at once, behind a spinner on the switch. No photo, for the Features
tab's ask and the member's Dashboard, is `has_photo` false and no photo waiting: one that
waits counts as added.

A member with one loads `/members/:id/image`. The route answers
`private, max-age=3600`, so a browser calls the team's records at most once an hour for
each member. [Web.MemberPhoto](../lib/web/member_photo.ex) builds the path, with
`members.photo_changed_at` as `?v=`: when SAR Duty last set or removed the photo. So a
photo just saved shows at once, past the cached one. A photo changed in D4H's web app
shows within the hour.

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
  cuts the square where the member placed it and sends it through SetMemberPhoto, as
  step 4 does. A refusal leaves the photo waiting and says why (`D4H.error_text/2`). So
  does a store that does not give the file: the team admin is told to try again, here
  and in Fix the framing.
- **Fix the framing** opens the waiting photo in Change photo (`&waiting=1`), where the
  member placed it, with step 3's tools, so a team admin moves it rather than declining
  for it. Its button is Accept photo, and saving accepts it as placed now. No other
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

Clean up removes a photo's background and centres the face (#1031). It will run on a
function in Calgary that does not exist yet, so it is **off in production**, and with it
off no page mentions it: everything above is how Member photos works today.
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
- **A waiting photo keeps both**: `cleaned.jpg` in the store beside the photo as
  taken, its size on the row, and `member_photos.clean_up`, whether the switch was on,
  which says which photo `x`, `y`, and `side` are on. `?shape=cleaned` serves the
  cleaned-up photo, and `?shape=placed` cuts the square from the one the switch showed.
  A team admin's own Add a photo waits for nobody, so it keeps neither.
- **Fix the framing** gets the switch, where the member left it, for a photo with a
  cleaned-up copy. The photo the member placed starts where they placed it, and the other
  from the middle square. Saving sends what the switch shows, and Accept photo on the
  tab what the member's switch showed.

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

## Activity photos

Photos from an activity sit on its Overview, under the map (#1032). Members who
attended add theirs, and a team admin checks each photo before the team sees it, a team
admin's own too, unless the team turns that off. Exercises,
events, and incidents all take them. An activity with logged time, such as chores,
never does (`Activity.takes_photos?/1`).

Every photo is one the team may post on its website and social media. Add photos says
so as its first rule, with no box to check, and no photo carries a flag. A sensitive
photo the team keeps to itself does not belong here.

Activity photos has no page, no tab, and no link in the side navigation. Its one page
is Add photos. Two rounds of design cut the rest: a team's Photos page, an activity's
Photos tab, stars and Best of the year, Show first, Edit photo, Export for a post,
captions, a setting for which kinds of activity take photos, and the email that asked
everyone who attended.

### Its switch

`teams.activity_photos_enabled`, off on a new team, set on the Features tab as Activity
photos, through `SetTeamFeature`. `Team.activity_photos?/1` reads it, and
`AddActivityPhotos.available?/1` is the one test pages ask: the switch, and a file
store. It needs no member logins: with them off, only team admins add photos. With it
off an Overview is as it was, Add photos and a photo's file are not found, and Needs
attention lists none.

Under it is a second switch, A team admin checks photos first,
`teams.activity_photos_checked`, on to start (`Team.checks_activity_photos?/1`). On,
every photo waits for a team admin, whoever added it, so everyone has one way, as with
chores. Off, a photo shows as soon as it is added, and photos already waiting stay
until someone accepts or deletes them.

### On the Overview

[Web.Components.ActivityPhotos](../lib/web/components/activity_photos.ex) draws them,
and [Web.ActivityLive](../lib/web/live/activity_live.ex) owns the events. `/styles/activity-photos`
shows each part.

- **The map stays where it is**, with photos or without, on a phone too.
- **The photos** are thumbs under the map: up to 8, one height, each at its own shape,
  so a portrait is narrow. Nothing on the page crops a photo. Each opens the viewer.
- **All 12 photos** shows when the activity has more than 8, and opens the viewer at
  the first.
- **Add photos** is in the sidebar's Actions, for whoever may add now. It is the one
  action a member gets there.
- **The order** is the oldest added first (`ActivityPhoto.for_activity/2`).
- **Waiting**, for a team admin, is under the photos: every photo that waits as a
  checked tile with the whole photo inside it, and Accept and Delete for the checked
  ones. A team admin's own start unchecked, for another team admin to accept, and Check
  all checks them too: a team may have one team admin
  ([AcceptActivityPhotos](../lib/app/operation/accept_activity_photos.ex),
  [DeleteActivityPhotos](../lib/app/operation/delete_activity_photos.ex)). Needs
  attention opens the page there, with a row for each activity that has photos
  waiting, the longest wait first (`ActivityPhoto.waiting_by_activity/1`).
- **A member's own photos that wait** show to them alone, each with Delete, for one
  picked by mistake. Nobody else on the team sees a waiting photo, on the page or by its
  file's address (`ActivityPhoto.visible/2`).

### The viewer

One photo over the Overview, at `/teams/:subdomain/activities/:id?photo=:photo_id`. The
server draws it, so the address opens it, and the page under it keeps its place and its
checked boxes. Previous and Next are links, and the `PhotoViewer` hook
([photo_viewer.js](../assets/js/photo_viewer.js)) opens the dialog and clicks them for
the arrow keys and a swipe. Close, Escape, and a click outside go back to the Overview.

It shows the whole photo, and says where it is in its list and who added it and when.
A photo that waits goes through the waiting ones. Its actions:

- **Accept photo**, a team admin's, on one that waits.
- **Download original**, a team admin's.
- **Delete photo**, a team admin's on any photo, which is how one is taken down when
  someone in it asks, and anyone's on a photo they added
  ([DeleteActivityPhoto](../lib/app/operation/delete_activity_photo.ex), `may?/2`).

### Adding photos

Add photos, `/teams/:subdomain/activities/:id/photos/new`
([Web.ActivityPhotoFormLive](../lib/web/live/activity_photo_form_live.ex)), has Change
photo's layout: the photos on the left and the rules in a panel beside them. On a phone
it is one column, rules first. It opens for whoever may add
([AddActivityPhotos](../lib/app/operation/add_activity_photos.ex), `check/2`): a member
who attended, or a team admin on any activity, a coming one too.

- **The rules** show every time: the team may post these photos on its website and
  social media, no one the team came to help and no one from the public unless they
  said yes, no licence plates, house numbers, or maps of a search, and ask a member
  before adding a close-up of them.
- **Up to 20 photos a send, 25 MB each.** A computer gets a box that takes photos
  dropped on it, and Select photos. A phone gets Take a photo, which asks for the
  camera on its back, and Select photos. Each photo uploads when picked and is read at
  once, so one SAR Duty cannot read, one over 25 MB, and the 21st are refused by name.
  The photos picked show as thumbs at their own shape.
- **Add with no photo picked** says so on the Photos box. A file the page refuses is
  named in a toast.
- **Every photo waits for a team admin**, a team admin's own too, unless the team
  checks none.

### What is kept

[Service.ActivityPhoto.prepare/1](../lib/service/activity_photo.ex) reads each photo:
HEIC becomes JPEG, and location and camera data go. Three files are kept in the file
store ([files.md](files.md)), never in SQLite: the original at its full size, a copy to
show up to 2048 px, and one for thumbs and tiles up to 600 px. The row,
[ActivityPhoto](../lib/app/model/activity_photo.ex), names them and holds who added it
and who accepted it. Nothing reaches the team's records.

One route serves a file, `/teams/:subdomain/activities/:id/photos/:photo_id/file`, with
`?size=tile`, `show`, or `original`. An accepted photo is anyone's on the team, and a
browser keeps it a day. A waiting one is a team admin's or the member's who added it,
and nothing keeps it. Deleting a photo deletes its files first, then its row. Deleting
a team deletes its files once its snapshot is no longer kept
([DeleteTeam](../lib/app/operation/delete_team.ex)).
