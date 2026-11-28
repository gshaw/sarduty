# Organizations

<!-- cspell:ignore OSARVA SRVTC -->

A team can belong to one parent organization, like BCSARA (bcsara.com). Its cards and
check pages then carry the organization's name and logo instead of SAR Duty's. Issue #87
has the design of its own verify host.

Western Search and Rescue Association (WESARA) is the made-up one (#963), with Coast
Range SAR and Silver Basin SAR as its teams: in the reports sample database, the dev
teams (`/orgs/wesara`), and a copy in every demo ([demo.md](demo.md#the-cast)).

## Its space and its admins (#512)

Each organization has its own space at `/orgs/:slug`, beside a team's space, SAR Duty
admin, and account settings. A SAR Duty admin creates it in Admin › Organizations, then
types in its **organization admins'** emails on its Organization admins tab.

- **Organization admins** log in with that email alone, like a login grant: no D4H match
  (`Accounts.may_log_in?/2`). A SAR Duty admin's login still needs D4H (#141), so the
  form refuses a SAR Duty admin's email. Organization admins can't add other organization
  admins. Opening their pages stamps `organization_admins.last_seen_at`, at most hourly,
  never `users.last_seen_at`, which would make their own team look recently used.
- **They keep** its name, short name, website, time zone, and logo (General), and its
  hours tags (Hours tags). Saving General queues pass updates for its teams; hours tags
  are not on a pass, so saving them records an `organization_hours_tags_changed` event
  with the old and new tags instead.
- **They see each team's totals, never its people**: no member names, emails, phone
  numbers, or team pages. A test sweeps every `/orgs` page from the router for seeded
  names, emails, and phones.
- **The organization's time zone** is for dates about it, such as an organization
  admin's Last seen. A team's row keeps the team's own zone.
- **Who acts is checked in the code that acts**, not just the page:
  `OrganizationAdmin.add/3` and `remove/3` take SAR Duty admins only.
- **Only SAR Duty admins add and remove its teams**, from its Teams page. Adding a team
  is when a SAR Duty admin checks it is real, so its organization admins can then turn
  on its ID cards ([member-cards.md](member-cards.md)). Add a team offers only teams in
  no organization; a SAR Duty admin moves a team by removing it from one organization,
  then adding it to the other. `SetTeamOrganization` does both: it refuses a team whose
  own hours tags would repeat the organization's, queues its pass updates, records an
  event, and emails its team admins who have logged in to SAR Duty (`TeamAdminMailer`,
  Reply-To `support@sarduty.com`). Its ID cards stay on or off. Adding, removing, and
  turning ID cards on or off each confirm first, naming who gets the email for a SAR Duty
  admin and counting them for an organization admin (#1128). Team settings › Admins
  lists the team's organization admins and the SAR Duty admins, so its team admins know
  who to reach.
- The `/orgs/:slug` pages share one `live_session` and an `:ensure_org_access` hook that
  404s anyone who is neither its organization admin nor a SAR Duty admin.

## Its forms

An organization hosts its agency forms for its teams (#950), such as the claim a BC team
sends EMCR after an incident. Its Forms page, `/orgs/:slug/forms`, lists them, and each
has its own page.

- **Its organization admins and SAR Duty admins write them**, as a team's admins write
  the team's own: New form from the agency's PDF, then Change form, with AI writing
  (#1089, [ai-writing.md](ai-writing.md#forms)). Saving checks it on each of the
  organization's teams ([documents.md](documents.md#an-organizations-forms)).
- **Organization admins see each one**: its sample, printed on Coast Range SAR, a made-up
  team, what it reads and asks, its page, and its text. They set it Off, Testing (draft
  PDFs only), or On (team admins publish it) for every team (#970).
- **Once on, it shows for every team** in the organization, for team admins only. A team
  with no organization has none. A team can also keep its own forms, which SAR Duty
  turns on per team ([documents.md](documents.md#a-teams-own-forms)).

BCSARA's are EMBC's Task Report Form, on the page D4H draws, and EMCR's Expense
reimbursement request and the request's Supplement, in D4H's layout
([documents.md](documents.md#preparing-a-form)).

WESARA's is a made-up Task report (`priv/forms/wesara`, #963), on its own two-page page
drawn by Typst. It reads only an activity's own fields, so it prints on any team, and
each demo's WESARA and the dev WESARA get it, on (`App.Operation.AddDemoForms`). Saving
checks a form on every team in the organization, so one that reads an agency's custom
fields, like EMCR's, fails for a team without them, D4H or Records. A demo's WESARA
owns 27 incident fields in Records (#1003), but its form still reads none of them.

## What an organization changes today

- **Its verify page**, `verify.sarduty.com/orgs/<slug>`, shows the organization's logo and
  short name in the bar and its name in the footer. The check itself is unchanged, since
  it works for any card. The host on the right and the "Powered by" footer stay, since the
  host is what checkers are told to look for.
- **A card's result keeps the team's brand.** The organization's name goes under the team
  name, as plain text. Its "Check another card" button goes back to the organization's
  verify page.
- **The back of the pass** says who issued it: "North Shore Rescue, a member team of BC
  Search and Rescue Association", with no SAR Duty. The front doesn't change.

- **Which D4H tags count as hours** on its teams' tax credit letters (#289). The OSARVA
  teams tag activities `SRVTC Primary Activity` and `SRVTC Secondary Activity`, and
  can't change them. Blank keeps `Primary Hours` and `Secondary Hours`. Letters still
  say "Primary Hours" and "Secondary Hours"; only the tags that feed them change. Letters already made keep their hours, and the letter list marks the
  ones that changed. A team names any tag its organization leaves blank, and a team with
  no organization names its own, in **Settings → Hours tags** (#323).

Saving an organization's General settings queues a pass update for each of its teams, so
phones pick up the new back of the pass in a minute or so.

The card's QR code and "how to check" text still say `verify.sarduty.com`. That changes
only when the organization has its own host.

## What an organization never sees

A team's D4H field marked RESTRICTED is the team's alone: D4H keeps it from rolling up
to the organization (#681). Nothing an organization sees in SAR Duty may read one: its
space, its reports, or AI writing for an organization when there is one. A report across an
organization's teams uses the organization's own fields, such as BCSARA's Agency File #,
which mean the same thing on every team. As organization features grow, check each new
one against this. See [custom-fields.md](custom-fields.md#restricted-fields-and-organizations).

## Giving an organization its own verify host

Not built yet. When an organization wants `verify.bcsara.com`:

1. **They add a DNS record**: `verify` CNAME `verify.sarduty.com`. Organization settings
   will show the exact record once #87 builds this. The target is the verify host, not the app, so if
   verify ever moves, one record of ours moves every organization. On Cloudflare it must
   be DNS only (grey cloud), or Fly can't issue the certificate.
2. **They agree** to give notice before removing it, so cards can move back to
   `verify.sarduty.com` first.
3. **We add the certificate**: `fly certs add verify.bcsara.com`, then
   `fly certs show verify.bcsara.com` until it's issued.
4. **We ship the code** that reads the host, below, and set it on the organization.

The router already serves the verify site on any `verify.` host, so the page renders on
the new host as soon as DNS and the certificate work. Its LiveView won't connect until
`check_origin` allows the host.

What the code for step 4 needs:

- A `verify_host` on the organization, set in /admin once the certificate is issued.
- `MemberCard.qr_url/2` and `MemberCard.how_to_check/1` take the team's host. The QR
  change alters every pass's fingerprint, so each phone gets one silent update.
- `check_origin` as an MFA that allows `sarduty.com`, `verify.sarduty.com`, and every
  organization host. Not `:conn`: behind Fly's proxy the app sees http on 8080.
- The page's scanner trusts every organization host
  ([Web.VerifyHost.trusted_hosts/0](../lib/web/verify_host.ex)).
- Branding by host: a `verify.` host that matches an organization shows its brand on the
  start page; an unknown one redirects to `verify.sarduty.com`. Only brand hosts we've
  added, since anyone can point a domain at us.
- A card opened on another trusted host redirects to its own, so the address bar always
  matches what the card says.
