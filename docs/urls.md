# URLs

How paths are named, and which ones can never move. Issue #153 set these rules when
team pages moved under `/teams/`. [test/web/router_test.exs](../test/web/router_test.exs)
enforces the top-level list and the held URLs.

## Rules

- **Plural kebab-case nouns**: `/members`, `/tax-credit-letters`.
- **A URL says what its page says**, in the glossary's words ([writing.md](writing.md)):
  `/settings/admins` for the Admins tab, not `managers`. It moved from `managers` to
  `/settings/team-admins` on 2026-10-28, and to `/settings/admins` on 2026-11-13
  (#1076), when it began to list the organization's and SAR Duty's admins too, both
  with no redirect. The Tax credit letters tab became Signer,
  `/settings/signer`, on 2026-11-10, when the team's address moved to General (#995);
  `/settings/tax-credit-letters` went with no redirect.
- **Local ids, never D4H ids**: `/members/42`. D4H ids stay in `d4h_*_id` columns.
- **A record's page only shows it; `/edit` changes its fields** on its own page, with
  its own Actions link (decided 2026-10-28). A group or qualification is only a title,
  so its link says Rename, but the path is still `/edit`. Rename file has no page: it's one
  value with nothing else to weigh, so it's a dialog (/styles/confirm-dialog#field).
  Delete has no page either: its
  Actions link opens the confirm dialog on the record's page (`Web.DeleteConfirm`,
  decided 2026-10-29), so a delete is one step. An activity's tabs are `/activities/:id` (Overview), `/members`, `/travel`,
  `/equipment`, `/fields`, `/forms` (#1018), `/files` (#1184), and `/history` (Members moved off `/activities/:id` on 2026-11-03,
  with no redirect), a member's and an equipment item's custom fields are `/fields` too,
  and an item's history `/history`;
  adding goes under the tab it adds to, `/equipment/add` and `/members/add`, and
  changing too, `/fields/edit`. The team's own field values change at
  `/teams/:subdomain/settings/fields/edit`, under General, `/settings` (#1056); the
  router puts it before the Fields tab's `/settings/fields/:id`. An organization's form on an activity is
  `/forms/:form_id`, and its PDF a post to `/forms/:form_id/pdf` (#950). A step of the Members tab, on its own LiveView, is under
  it too, such as `/members/ask` (#766, #895, #920). The tab and its steps keep its filters
  in the query, `?group=`, `?status=` (the reply tile, such as `no-reply`), and `?q=`
  (the name search), so Cancel opens the tab as it was (#920).
- **The Calendar is `/activities/calendar`** (#1237), for team admins and members, with
  `?month=2026-12` for another month and `?activity=incident` for one kind, as on
  Activities. The router puts it before `/activities/:id`.
- **An activity's files are under its Files tab** (#1184): the tab is
  `/activities/:id/files`, with its choices in the query (`?sort=`, `?access=`,
  `?view=list`), where Add files adds in place, a file's page is `/files/:file_id`, and
  its bytes `/files/:file_id/file`, with `?size=show` or `tile` for a smaller one and
  `&download=1` to save it. An equipment item's are the same under
  `/equipment/:id/files`, where its model's files open too. A model's are the same under
  `/equipment/models/:id/files`, so they open with no items. Renaming a file changes no
  address.
- **A member's photo is under the member** (#1028): a team admin's Change photo is
  `/members/:id/photo`, with `?from=card` when it goes back to the ID card tab, and
  `&waiting=1` to open the photo the member added (#1029), whose file is
  `/members/:id/photo/waiting` while SAR Duty keeps it. A member's own Change photo is
  `/me/photo`. No `/photos` page under a team: the email's link, `/photos/:token`, is
  the only one.
- **Checks are under `/checks`** (#407): Checks, with `?view=yours`, a checklist's
  page `/checks/:id`, and `/checks/new` and `/checks/:id/edit`. A check belongs to its
  item: the item's Checks tab is `/equipment/:id/checks`, running one
  `/equipment/:id/checks/new`, the sticker's link, and a check's page
  `/equipment/:id/checks/:check_id`. A Not in D4H problem's photo is
  `/equipment/:id/problems/:problem_id/photo`, and its Add item
  `/equipment/new?problem=:id` (#1224). Stickers print from `/checks/stickers/pdf` and an
  item's from `/equipment/:id/sticker/pdf`. Print labels is `/equipment/labels`, and a
  run's sheet `/equipment/labels/:id/pdf` (#1224); the router puts both before
  `/equipment/:id`.
- **A batch is under Equipment** (#1224): `/equipment/batches/new`, then
  `/equipment/batches/:batch_id` for where it starts, `/items/:id` for a draft,
  `/existing/:id` for an item the team has, and `/items/new`, `/items/:id/edit`, `/scan`,
  and `/scan-more`, with the place they add to in the query, `?in=draft-3` or
  `?in=item-12`, local ids both. A team admin's are `/categories`, `/review`, and
  `/results`. A draft's photo is `/photos/:id`. `?resume=true` on the batch opens where
  the person last worked, so the Dashboard and Equipment can link it.
- **Team pages live under `/teams/:subdomain`**, including the team's settings
  (`/teams/:subdomain/settings`, `/settings/admins`). General only shows the team, so
  its form is Change team, `/settings/edit`, its logo's `/settings/logo` (#1075), and
  its key's `/settings/access-key`, the old tab's URL (#1076). Who gets each
  notification is `/settings/notifications/:kind`, such as `get-help` (#847). The URL names
  the team a page acts on; there is no hidden "current team" for a page to change.
- **One URL per thing, for everyone on the team** (#406). A team admin and a member open
  the same `/teams/:subdomain/…` page; their role decides what it shows.
- **A member's own page is `/teams/:subdomain/me`**, Your membership, with the year page
  (`/me/activities?year=`), its Change pages (`/me/mobile`, `/me/address`, `/me/emergency-contacts`, `/me/fields`),
  and their downloads under it (#156, #406). Add to calendar is the activity's own,
  `/teams/:subdomain/activities/:id/calendar`, for anyone on the team. It names the team; the member is always the
  person logged in, or the member a team admin views as (#425). The old `/me/card`, `/me/qualifications`, `/me/hours`,
  `/me/milestones`, and `/me/tax-credit-letters` pages are gone with no redirects. See
  [members.md](members.md).
- **Organizations are `/orgs/:slug`** on both sites. On the app it is the organization's
  space (#512): `/orgs/:slug` (Teams), `/orgs/:slug/teams/new` (Add a team),
  `/orgs/:slug/teams/:subdomain`, `/orgs/:slug/settings`, `/settings/admins`,
  `/settings/hours-tags`, and its forms (#950): `/orgs/:slug/forms`, `/forms/new`,
  `/forms/:id`, `/forms/:id/edit`, and the PDFs `/forms/:id/page` and `/forms/:id/try`.
  A team's own forms are under `/teams/:subdomain/settings/forms` (#1083), where
  `/:id/edit` is Change form, written with AI writing, and Replace form is
  `/:id/replace` (#1089). A team can't have the subdomain `new`, which Add a team would
  hide; the Team changeset refuses it. `/admin/orgs/:id` went with no redirect. The verify site's
  `/orgs/:slug` is matched by host first, so the two never meet.
- **Nothing fixed directly under `/teams/` or `/orgs/`.** It would block a team or an
  organization with that name. That's why sign-up is `/signup`, not `/teams/new`.
- **Top-level paths are a short list**: `teams`, `orgs`, `admin`, `account`, `signup`,
  `login`, `logout`, `replies`, `reminders`, `cards`, `wallet`, `styles`, `terms`,
  `privacy`, `agents`, `agents.md`, `changelog`, `changelog.md`, `maps`, `.well-known`,
  `security.txt`, `llms.txt`, `letters`, `theme` (Web.ThemeController), and `dev` in development. A
  new one is added to the router test on purpose. `agents` holds what agents read: `/agents`
  and `/agents.md`, the lander, How to
  write a report at `/agents/reports` and `/agents/reports.md` (#803), How to check an ID
  card at `/agents/id-cards` and `/agents/id-cards.md`, and pages next. A
  team's reports are under its team. `/changelog.md` is the changelog as text.
- **Files crawlers and agents look for** (#824): `/.well-known/security.txt` on both
  hosts, with `/security.txt` redirecting to it; `/llms.txt`, the agents lander plus the
  style guide; `/robots.txt`, which blocks nothing; and the root `apple-touch-icon` copies
  and `manifest.webmanifest`.
- **Search vs agents** (#824): nothing is blocked. Routes kept out of search pipe
  through `:noindex`, which sends `X-Robots-Tag: noindex`: the whole verify host,
  `/replies/:token`, `/reminders/:token`, `/cards/:token`, `/photos/:token`, wallet, and `/maps`. Public pages, `/agents` and `/styles` included, stay indexable. The router
  test puts every route in one group, hidden, logged in, or public, and fails on a new
  one until it's classified.
- **Anything printed on a card goes through the verify site**, so it stays short and never
  depends on a team page's path.
- **Build paths one way**: `~p"/teams/#{team}/members"`. `App.Model.Team` derives
  `Phoenix.Param` on `subdomain`, and `App.Model.Organization` on `slug`, so a future move
  is one router change and a grep.

## Held outside the app

Devices, Google, Apple, and shared links hold these. They don't move.

- `/wallet/v1/…`: Apple's web service path, in every issued pass.
- `/teams/:subdomain/me/card/apple-wallet`, `/me/card/google-wallet`, and
  `/me/tax-credit-letters/:id/pdf`: a member's downloads, kept so saved links keep
  working.
- `/wallet/google`: Google Wallet's save and delete callbacks, set on the pass class.
- `/replies/:token` and `/reminders/:token`: a reminder email's links, to reply and to
  turn reminders off (#444). Mail apps post to `/reminders/:token` for one-click
  unsubscribe.
- `/cards/:token`: an ID card email's link to the card's page (#952), with
  `/cards/:token/apple-wallet` and `/cards/:token/google-wallet` behind its badges, and
  `/cards/:token/image` and `/pdf`, the card it draws (#973).
- `/photos/:token`: the link in an email that asks for a photo (#1030), which opens Add
  a photo for the member asked. It works for 30 days.
- `/teams/:subdomain/logo`: Google Wallet objects fetch it.
- `/teams/:subdomain/take-attendance`: teams print a QR code of it for the hall (#475).
- `/teams/:subdomain/equipment/:id/checks/new`: a checklist sticker's QR code (#407).
- On the verify site: `/:code` (the QR code), `/:code/photo`, `/:code/banner` (the Google
  Wallet banner), `/orgs/:slug`, `/samples`, the sample ID cards (#854), and `/api/v1/cards/:code`,
  the card check as JSON that apps scanning cards call (#299). A change that breaks those
  apps goes in `/api/v2`.

Card images always use SAR Duty's verify host, even for an organization with its own,
since Google Wallet objects hold the banner URL.
