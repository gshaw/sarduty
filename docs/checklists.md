# Checklists

A member scans the sticker on an item and runs a short checklist on their phone, one tap
a line (#407). Checklists live in SAR Duty, since D4H's API can't create an inspection,
choose its items, or record who did a check. Each check is kept the way D4H keeps one,
a result per line and a repair per problem, so sending finished checks to D4H later is a
mapping, not a redesign.

The team's `checklists_enabled` turns it on (`Team.checklists?/1`). It has no switch
yet: the first PR builds checklists and checks with no team seeing them, and the second
adds the Features switch with problems taking an item out of service.

## Pages

- **Checks**, `/teams/:subdomain/checks` (`Web.CheckCollectionLive`): one page for
  everyone, like Chores. Team admins get Checklists; anyone with an own member gets
  Yours, the checks they saved. A view the reader doesn't get is not found.
- **Add checklist** and **Change checklist**, `/checks/new` and `/checks/:id/edit`
  (`Web.ChecklistFormLive`), and a **checklist's page**, `/checks/:id`
  (`Web.ChecklistLive`): team admins only. Members read a checklist on the run page.
- **Run a check**, `/equipment/:id/checks/new` (`Web.CheckRunLive`): the narrow layout,
  for anyone logged in to the team. It's the sticker's link, so it never moves.
- **A check's page**, `/equipment/:id/checks/:check_id` (`Web.CheckLive`), and the
  item's **Checks** tab, `/equipment/:id/checks`, for everyone on the team. The tab
  shows while a checklist covers the item or it has a check.

## Rules

- **What a checklist covers**: the team's items In service or Unserviceable, never any
  other status: every one of its category or model, matched by the copy's D4H ids, or
  the ones picked by name (`Checklist.covering/1`, `covered_items/1`). An item that
  joins the category or model later is covered with nothing to set up.
- **Lines** are plain text, one a line, 100 characters at most (D4H's step limit). A
  line that starts with # is a heading. A checklist can't hold the same line twice,
  ignoring case (`SaveChecklist.parse_lines/1`).
- **A line is its text.** An open problem matches by item and line text, ignoring case
  and the ends (`Checklist.line_key/1`), across checklists: one flat tire is one problem
  however many checklists ask about tires. A unique index on an item's open problems by
  that key makes a second impossible.
- **A check is a member's**: the reader's own member, the one they log in as or, for a
  team admin, the member with their email (`Reply.replier/2`). Someone with none sees the
  run page without Save check.
- **Saving checks again under the item's lock** (`SaveCheck.locked/2`): that Checklists
  is on, that the checklist still covers the item, and that it hasn't changed since the
  page opened. A Problem on a line the page showed open, whose problem closed since,
  saves nothing, and the line shows as new. A problem opened on a line since the page
  opened takes the answer, and no problem is added. Mark fixed and Retire item take the
  same lock. It's in memory, which holds on the one machine; never a database
  transaction, which would hold SQLite's write lock across a D4H round trip.
- **A check keeps the name and lines it was saved with**, so a change to its checklist
  reaches only checks to come. Deleting a checklist leaves its checks and problems.
- **Checks and problems go with their item**: deleting it, by Delete item or by the
  sync, deletes them.

## Tables

`checklists`, `checklist_items` (items picked by name), `checks`, `check_answers` (each
heading and line as it read, with its answer and the problem it reported), and
`equipment_problems`. Each has a `team_id`, and `App.Operation.DeleteTeam` lists them.

## Still to come

The second PR: problems taking an item out of service (a change set of source
`checks`), Mark fixed, Problems, due days and For you to do, stickers, and the Features
switch.
