# Checklists

A member scans the sticker on an item and runs a short checklist on their phone, one tap
a line (#407). Checklists live in SAR Duty, since D4H's API can't create an inspection,
choose its items, or record who did a check. Each check is kept the way D4H keeps one,
a result per line and a repair per problem, so sending finished checks to D4H later is a
mapping, not a redesign.

The team's `checklists_enabled` turns it on (`Team.checklists?/1`), from the Checklists
switch on Features. Off hides every page, tab, link, and Dashboard line, and deletes
nothing.

## Pages

- **Checks**, `/teams/:subdomain/checks` (`Web.CheckCollectionLive`): one page for
  everyone, like Chores. Team admins get Checklists and Problems, every open problem
  with Mark fixed; anyone with an own member gets Yours, the checks they saved. A view
  the reader doesn't get is not found.
- **Add checklist** and **Change checklist**, `/checks/new` and `/checks/:id/edit`
  (`Web.ChecklistFormLive`), and a **checklist's page**, `/checks/:id`
  (`Web.ChecklistLive`): team admins only. Members read a checklist on the run page.
- **Run a check**, `/equipment/:id/checks/new` (`Web.CheckRunLive`): the narrow layout,
  for anyone logged in to the team. It's the sticker's link, so it never moves.
- **A check's page**, `/equipment/:id/checks/:check_id` (`Web.CheckLive`), and the
  item's **Checks** tab, `/equipment/:id/checks`, for everyone on the team. The tab
  shows while a checklist covers the item or it has a check.
- **Running a check without the sticker**: the item's sidebar lists the checklists that
  cover it, each with the arrow Actions use, and each name opens the run page on that
  checklist (`?checklist=`). The Checks tab lists them first too, each with How often,
  Next due, and Run check; there a team admin's name opens the checklist's page, which
  has Change checklist. Due for you and the Dashboard's To do link the same way.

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
  same lock. It's `App.Lock`, which both servers see, and never a transaction
  held open across a D4H round trip.
- **All OK** marks OK every line not answered yet, in one tap. A line answered Problem
  or Skip keeps its answer, note, and box.
- **Out of service.** A Problem answer's box asks to take the item out. Under the item's
  lock, SAR Duty reads the item from D4H, never the copy, which can trail it by 10
  minutes. In service there, it sends Unserviceable as a change set of source `checks`
  ([change-sets.md](change-sets.md)), after the check is saved, so a refusal never loses
  the check; any other status, and the check only asks. D4H having it retired or lost
  means the checklist no longer covers it, and nothing is saved.
- **The item's status is the one record of out of service.** SAR Duty keeps no record
  of which problem keeps an item out. The Unserviceable badge, Status's hint ("Since
  Cameron Ruiz's Weekly truck check on Dec 14.", while the newest status change on
  History is a check's write), and Needs attention's red read the copy's status. A
  problem stays open whatever the status, until a team admin marks it fixed or the item
  is retired.
- **Mark fixed** (`App.Operation.MarkProblemFixed`, `Web.MarkFixed`), for team admins
  on an item's Checks tab and on Problems. It reads the item from D4H for its confirm:
  Unserviceable there, it names the item's other open problems and offers Mark fixed
  and return to service. The return reads the item again under the lock, sends In
  service first, and closes the problem once that applies. A problem found since the
  confirm opened stops the return, and the confirm shows again naming it. Mark fixed
  alone writes nothing, so it works while D4H can't be read.
- **Retire item closes the item's open problems**, as retired, once the retire is sent,
  under the same lock. Needs attention counts open problems: red while one of their
  items is Unserviceable in the copy, amber otherwise, never snoozed.
- **When a check is due** (`Checklist.due_on/4`, `App.ViewData.CheckDue`): How often
  is Before each use, After each activity it goes on, Every week, 2 weeks, or 4 weeks,
  Every 2, 3, or 6 months, Every year, or Any time, the intervals D4H inspections use.
  A weekly or monthly checklist counts from the item's last check on it, or the day the
  checklist started covering it: weeks as days, months as calendar months, so Jan 31
  plus a month is Feb 28. After each activity, from the first activity the item was on
  that ended since. Due is a day in the team's zone, never a time. Checks › Checklists shows each
  checklist's last 12 weeks, Monday to Sunday, and its Next due. Due for you, on Yours,
  and To do on the Dashboard list what's due today or before for the reader's member,
  when the checklist's Who includes them.
- **Stickers** (`App.Operation.DrawStickers`, `priv/typst/check_stickers.typ`): Letter
  sheets of 2 × 4 in labels, 10 a sheet, where Avery 5163 puts them, so plain paper
  works too. Print stickers on Checks prints every covered item once, A to Z; Print
  sticker on an item fills the first label. Team admins only. The QR code is the run
  page's full address, from `Web.CheckSticker.url/2`, and never moves. A sticker is
  never an item's own code: that's a label, from Print labels on Equipment
  ([equipment.md](equipment.md#labels)).
- **A check keeps the name and lines it was saved with**, so a change to its checklist
  reaches only checks to come. Deleting a checklist leaves its checks and problems.
- **Checks and problems go with their item**: deleting it, by Delete item or by the
  sync, deletes them. Delete item's confirm counts the checks that go, with Checklists on
  or off.

## Reports

Three built-in reports, for team admins on a team with Checklists on (#1241), read the
subjects `checks`, `check_lines`, and `problems` ([reports.md](reports.md)). Checks done
is each check and what it found, and Checks' Checks done button opens it. Check log is
every line with its answer. Check problems is each problem and how it closed. Download CSV
has every row of each.

## Check several

Ten PFDs are ten D4H items, each with its own sticker and its own check. Check several
checks them on one page: on the run page, a gray Check several button starts SAR Duty's
own QR scanner, which goes on after each read, on a phone or iPad only and only for
someone who can save a check. Never the phone's own camera, which opens a new page for
each sticker.

- **A scan** reads the sticker's link by its path, on any host, through
  `Web.CheckSticker.item_id/2`, and looks the id up through the current team.
  `Web.CheckSticker.scan/5`, pure, decides: an item the picked checklist covers joins the
  list with the ok tone; one already listed does nothing; one it doesn't cover, or
  anything that isn't this team's sticker, says so with the error tone. The words show
  over the picture.
- **The list** starts with the page's own item, keeping its answers, then each item in
  the order scanned. Every other line starts OK. Tapping an item opens its lines;
  readings are asked on each item without a tap. A scanned item has Remove. The
  checklist can't change while the list shows.
- **Save checks** reads every item first: a missing answer, note, or reading saves
  nothing and opens that item. Then the checklist's rechecks run once
  (`SaveCheck.ready/3`). Then each item saves one ordinary check through
  `SaveCheck.call/6`, in list order, one lock at a time, so it can't deadlock with Mark
  fixed or Retire item. An item that fails its own rechecks stays in the list with why,
  and the saved ones leave it; with all saved, the page goes to Checks › Yours.
- **Nothing ties the checks together.** Each item's Checks tab, due day, problems, and
  out of service work as for a check of one item.

## Contents checks

A sticker on a truck compartment or a kit can run a check that it holds everything D4H
says it does. A checklist's **List what D4H says is inside** box (`checklists.contents`)
makes it one; it covers items as any checklist does, so South Fraser covers its
compartments' category and gets every compartment. Its typed lines are optional.

- **The lines** (`Checklist.contents/2`): each item the copy locates directly inside the
  scanned item (`d4h_container_id` is its `d4h_equipment_id`), In service or
  Unserviceable, A to Z, with its barcode or "No barcode". Typed lines follow, answered
  OK, Problem, or Skip as on any checklist.
- **One level only.** A kit inside is one line, with "12 items inside, on its own check"
  when a contents checklist covers it. Never flattened: a truck would be 100 to 327 lines.
- **Set up contents checks**, on an equipment batch's results
  ([equipment.md](equipment.md#equipment-batches)), opens Add checklist with the items
  the batch filled picked and the box checked.
- **Here or Missing** on each. All here marks Here on every contents line, and OK on
  every typed line, not answered yet.
- **Missing is a problem on the container**, "Missing: Headlamp 7", with an optional
  note (Where it was last) and the out-of-service box for the container, unticked.
  Problems, Mark fixed, Needs attention, and out of service work unchanged; Mark fixed
  means found. Nothing is sent to D4H about the missing item: a team admin sets Lost from
  Change item if it's gone. It closes by itself, as `:moved`, once a sync puts the item
  somewhere else (`EquipmentProblem.close_moved/2`, from
  `RefreshD4HData.UpsertEquipmentItems`).
- **The problem is keyed by the missing item** (`equipment_problems.missing_item_id`,
  `EquipmentProblem.key/1`), not its words, so renaming it in D4H never opens a second
  one. A unique index holds one open problem a missing item on a container. Deleting the
  missing item deletes its problem.
- **Scan barcodes** replaces Check several on a contents checklist. It reads item
  barcodes (`EquipmentItem.find_by_code/2`): a listed item is marked Here, with the ok
  tone. An item D4H has elsewhere joins **Also here**, with the error tone, saying where
  D4H has it. An item inside a listed kit only says so, with the ok tone.
- **Add label** on a line makes the next scan its label, with the ok tone ("CR0611 is
  Tourniquet 2's label."); the line reads "New label, sent to D4H when you save" until
  Undo label. A code another item has is refused (`EquipmentItem.claim_code/3`), under
  the lock again on save. Saving sends each label as the item's barcode in the check's
  change set, with its status, source `:checks`, then syncs. The answer keeps it
  (`check_answers.label`).
- **Also here** is a problem on the container, "Also here: Headlamp 9"
  (`equipment_problems.found_item_id`), with where D4H has it. D4H's API can't move an
  item, so a team admin moves it in D4H and the next sync closes it, as `:moved`.
- **Something else is here** adds an item D4H doesn't have: a name, and an optional
  photo, label, and note. It joins Also here as "Not in D4H", and saving makes a "Not in
  D4H: Pump bag" problem (`found_title`, `found_barcode`, and `photo_token`). The photo
  goes in the file store (`problem-photo`), never to D4H; it's a 160 px thumbnail on
  Problems. Members never add items to D4H: the problem's **Add item** opens Add item
  filled in from it (`/equipment/new?problem=:id`), with the container as Where it is,
  and saving the item closes it, as `:added`. It has no Mark fixed.
- **Check inside next** on a kit with its own contents check opens that check once this
  one saves. A check stays one level.
- **Saving checks the contents again** under the item's lock: when the copy's list
  differs from the page's, nothing is saved and the page lists them again.
- **A check keeps what it listed**: each contents line's answer keeps the item's title
  as it read and its id (`check_answers.contents_item_id`).
- **Not in v1**: D4H locations as containers (a place has no status), counts for
  supplies, Check several, a separate stocktake, and moving an item through D4H.

## Tables

`checklists`, `checklist_items` (items picked by name), `checks`, `check_answers` (each
heading and line as it read, with its answer, the problem it reported, and a contents
line's item), and `equipment_problems`. Each has a `team_id`, and `App.Operation.DeleteTeam` lists them.
