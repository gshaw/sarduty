# Equipment

Equipment in SAR Duty (#271): a copy of a team's D4H items and the items on each
activity. Templates, which add items, tags, and members in one step, are in
[templates.md](templates.md). This first step adds equipment to activities. Moving items, check-out, and
checklists come later.

## What SFSAR's D4H showed

Read from South Fraser's D4H on 2026-10-10, read-only:

- 1,136 items: 1,112 equipment, 17 supplies, 7 vehicles. 60 are retired and 19 lost.
- **D4H nests items through `location`, not `parents`.** `parents` is always empty. An
  item's `location` is a D4H location (5: the yard, the office, and a "Costing"
  location for rate items), another item (497 items: drawers in trucks, kits in
  drawers), or a member (216 items).
- 399 usages in the last 12 months, on 71 activities, almost all incidents. Most
  activities have 2 to 10 items. Only 4 sets repeat exactly.
- **SFSAR logs what went out, not what's in it.** The common usages are the trucks, the
  command phone, rate items ("SFSAR Command Rate"), the logistics trailer and its
  generator, and thermal cameras. Nobody logs a truck's 58 drawers and contents. So
  adding a truck adds the truck, not everything inside it.
- Equipment usages carry minutes (60 to 600, most often 120). Vehicles carry no km.
- **Barcodes** (read 2026-10-11): 648 items have one, all different, and 607 of those
  are in service. 473 are the team's own tags, `SF` and digits (SF0119). Another 76 are
  names such as "Manta 01" and "Vertex 10", 20 are like "65#01", and about 45 look like
  makers' codes. 4 are 12 or 13 digits, so UPC or EAN. Lowercase letters, spaces, and
  "#" rule out plain Code 39, so printed labels are likely Code 128 or QR.

## What Andrew said

Andrew answered our questions by email on 2026-10-11:

- The team prints its own labels from a template. Most are QR codes, some Code 128.
  "Manta 01" and the like are printed too. The 488 items without a barcode get no labels
  for now. A USB or Bluetooth scanner at the hall types into the search, which works.
- Scanning is mostly for finding an item, and later for checklists.
- An item from a search or a scan starts at a fixed number of hours, not the activity's
  length.
- Km for the trucks, yes. A truck does more on a task than drive from the yard to the
  site, so km are typed, not taken from the mileage report.
- The equipment page listed all 1,136 items, which was too many. It now opens on places,
  collapsed.
- Leave alone for now: "Same as last" (wait for feedback), who adds equipment (team
  admins), and check-out (stays in D4H).
- Checklists that matter most: truck weekly and truck pre-trip, perhaps filled in by
  members from their own login.
- He added a kit to an activity in South Fraser's D4H, which worked, and set up example
  kits there.

## The equipment page

On a D4H team with Equipment batches on, Add batch and the team's batches are here too
([Equipment batches](#equipment-batches)).

One table on every tile: the items grouped by place, a title row each with its count, and
the chain of items holding each one. Over 50 items with no search or filter, the groups
open collapsed, so the page starts as a list of places. A search or a filter shows its
results open. The browser tab remembers which places were opened, so Back from an item
lands on the list as it was. Places and items go A to Z by
[Service.NameSort](../lib/service/name_sort.ex), as every list of equipment does: case
doesn't count, and a number sorts by its value, so Radio 2 comes before Radio 10. Until
2026-12-17, In service opened instead on two short tables of counts, by place and by
category, which no other tile had. Category (D4H's "kinds") is a filter.

The stat switch (2026-10-29): All, In service (D4H's operational, as the item form names
it), Unserviceable, Lost, and Retired. Every page names a status with
`EquipmentItem.status_label/1`, so "In service" is the one word (#1014). Only All shows the status badge: each other tile
names its rows' status. Expires is a filter, not a tile: it cuts across every status, so
with In service it lists what to renew. It reads `BuildGroupRulePreview.expiry/2`, the
app's one expiry rule.

## Files on an item

An item's Files tab (#1184 Part 3) holds its own photos and PDFs and its model's, such
as a manual every item of the model shares. Only team admins add them. The item's first
photo every member sees, else its model's, leads the page's title, 64px tall. Files go with
their record: deleting an item, or a model, deletes their files, also when D4H stops
listing them, and a model merge moves the files to the model that stays. Members open an
item's page, its Fields and Files tabs, and its files, and Equipment itself (#1250).

## A model's page

`/equipment/models/:id`
([EquipmentModelLive](../lib/web/live/equipment_model_live.ex)) has two tabs: Items, and
Files at `/equipment/models/:id/files`. An item's Model and each model on its brand's
page open it. Its sidebar has the Brand and the Category, every one its items have, each
linked to its page, so the Items table has no Model or Category column. A file a team
admin adds there is the model's, so it shows on every item, and one no item has yet takes its manual first. An
item's Files tab adds to the model
too, with "These files are for". From the model's Files tab a file opens under the
model, not an item, so its way back is that tab. Rename model and Delete model are in
its Actions and nowhere else, and not on a model the organization owns. Members open it,
with no Add files and no Actions. With Files off, Items is the only tab.

## Items members hold

D4H can put an item's location at a member, and the copy keeps it as
`equipment_items.member_id` (#490). A member is a place, as in D4H.

- **What a member holds** is one function,
  [EquipmentItem.held_by/2](../lib/app/model/equipment_item.ex): the items D4H locates
  with the member, and whatever sits inside them, down to 10 levels, as the equipment
  page follows a chain. One recursive query, scoped by the team at every step, so another
  team's item with a matching container id never counts. Retired items count too: D4H
  still has them with the member, and the team may want them back (decided 2026-10-23).
  The member page, Your membership, and Equipment's member place all read it, so their
  counts always agree (decided 2026-10-23). On production that day 85 items sat inside 16 kits
  members hold, beside 1,683 held directly; one team had 55 inside 6 kits.
- **One table** shows what a member holds, in three places
  ([Equipment.held_table/1](../lib/web/components/equipment.ex)): each
  kit followed by what's inside it, with Item, Model, Where, Category, Barcode, Expires, and the
  equipment page's status badge for a retired, lost, or unserviceable item. Where says
  only what an item is inside, "First aid kit 6 › Splint pouch", as it does in a D4H
  location, and goes when nothing is inside another item
  ([EquipmentList.held_rows/1](../lib/app/view_data/equipment_list.ex)).
- **No location** is an item with no place, no member, and nothing holding it, which D4H
  stores as with the team. Every page says it that way, never "The team", which reads like
  a place (2026-12-17).
- **Where links** the place, the items something is inside, and the member who has it, on
  every table and on an item's page ([Columns.where_cell/1](../lib/web/components/columns.ex)).
  Each links for members too (#1250). On the place's own page, Where leaves the place
  out.
- **The member's Equipment tab**, `/teams/:subdomain/members/:id/equipment`, after Groups,
  shows only when they hold something, so the tab showing is how a team admin sees they
  hold gear. Members open it too (#1250). A sidebar list was tried first: kits in kits
  filled its 5 lines with one pack's contents, and a full kit of 58 was too long (decided 2026-10-23). A sidebar
  count, "58 items", followed and was dropped because it repeated the tab (2026-10-24).
- **Your membership** shows the table under Qualifications, with no links, so a member
  knows what to bring back. The sidebar is for short things.
- **Equipment, Where** lists the D4H locations, With members, and No location, then each
  member who holds something, as "With Sam Rivera". It was Place until 2026-10-27, a
  word the glossary gives saved places. It is a combobox, since a team has dozens of
  holders. The URL keeps `place=` so old links work, and takes the member's local id,
  `?place=member-12`, never the name, since two members can share one. The section
  heading names the member ("Sam Rivera") over the same table, here with the stat
  switch and the search. It opens on All, not In service, so its count is the tab's. With
  no place picked, the groups keep one With members, not one per member. There is no
  Member filter: it would conflict with Where.
- **With retiring members** (`?place=retiring`, #514) follows With members on a team
  with a Retiring group. It and With members are one table with a title row per member
  ("Sam Rivera · 3"), so the columns line up across members. Needs attention's "6 retiring members hold 16 items" opens it, and
  `EquipmentItem.holders/2` counts as the line does.
- `place=member-<id>` for another team's member, or for a member who holds nothing,
  lists nothing, like an unknown place.
- **D4H won't retire a member who holds items** (2026-10-23): "Before a member is
  retired, all their issued equipment must be returned to the team's inventory." So the
  badge for a retired member with items, a With retired members place, and a Needs
  attention line on the team home were dropped (#494, closed). The member's Equipment tab
  is the list to work from before retiring them. The weeks between leaving and retiring
  are the Retiring standing (#514); see [Retiring](members.md#retiring).

## Adding equipment to an activity

The activity page has an Equipment tab, `/activities/:id/equipment`. "Add equipment"
there opens `/equipment/add`, a page that builds a list to send, from:

1. **Same as last incident** (or exercise, or event): the items on the newest earlier
   activity of the same kind that has any, with their minutes.
2. **A search** by name, barcode, or serial. A found item starts at 2 hours, South
   Fraser's most common.
3. **Scanning barcodes** with a phone's camera, which adds each item as it reads it.

Retired and lost items are left out, and so is any item already on the activity. Each
line's hours can change before sending. A vehicle's line takes km instead, typed, and
blank sends none; D4H takes no hours for a vehicle. Sending is a change set of source `equipment`
([ChangeActivityEquipment](../lib/app/operation/change_activity_equipment.ex)), one
`create_equipment_usage` row per item. The applier reads the activity's usages first and
skips an item D4H has on it now, since D4H would count it twice. A published activity
still takes equipment. Change on an item on the activity sets its hours, or a vehicle's
km, as an `update_equipment_usage` row (#876): D4H's `PATCH /equipment-usages/{id}` takes
`duration` and `distance` on any item, so the row sends only the one the item counts.
A supply's count can't change here, as it can't be added. Removing an item is a
`delete_equipment_usage` row. After any of them, the activity's usages are read back from
D4H.

## The copy

The nightly refresh copies items and usages after groups, and the sync every 10 minutes
watches `equipment` and `equipment-usages` like the other small lists: see
[d4h-sync.md](d4h-sync.md). Items and usages D4H stops listing are deleted. A D4H team
without the equipment module answers 403, so its copy stays empty.

Each item keeps D4H's costs (#950): per km, per hour, and per use, in whole cents as D4H
holds them, for EMCR's claim. An item with no cost of its own takes its kind's, so a
kind's change reaches the copy with the next change to its items, or the nightly
refresh. South Fraser's D4H, read 2026-11-07, prices its vehicles at 67 per km, EMCR's
$0.67, so the unit is cents. Reports read them in dollars as `cost_per_km`,
`cost_per_hour`, and `cost_per_use`. SAR Duty Records has no costs, so they're blank.

The copy also keeps the team's brands, models, kinds, places, and retired reasons, each
with its D4H id and including the ones no item has, and each item keeps the ids of its
brand, model, kind, and retired reason, its notes, and its retired date (#1149). The
brands, models, and kinds a team's list includes from its organization are marked as the
organization's. Every list is read inside the equipment's 403 and 404 check, so a list
SAR Duty Records doesn't serve skips the whole copy, not half of it; Records serves each
before this shipped. The migration that added them forgot every team's equipment head,
so the next sync read the equipment whole, and that first read added no History line.

Each item keeps the titles of its D4H brand and model (#1142), read from the item, where
D4H embeds both; its "none" is an object with no title. The Equipment tables show them as
one Model column after Item, "Motorola APX 900", the item page as Brand and Model, and
reports as `brand` and `model`. A brand or model the refresh sees change adds no History
line, so the first refresh after they shipped didn't touch every item's History. On a
Records team, Change item sets both, found or added by name ignoring case; D4H's item
change takes neither. Both boxes suggest the names already on the team's items, most
used first, and Model only the typed brand's; a new name can still be typed.

## Scanning barcodes

On a phone (a touch screen, by CSS `pointer: coarse`), "Add equipment" shows "Scan
barcodes" and the equipment page shows "Scan a barcode". Both use the door's
[scanner](../lib/web/components/scanner.ex) with `reader={:barcode}`.

- A scan matches an item's barcode exactly, ignoring case and spaces at the ends, and
  then its serial ([EquipmentItem.find_by_code/2](../lib/app/model/equipment_item.ex)).
  A part of a barcode matches nothing, unlike the search.
- On "Add equipment" the camera keeps going. Each read adds the item at 2 hours, or says
  why not: no item has that barcode, it is already listed or on the
  activity, or it is retired or lost. A tone says which, as at the door.
- On the equipment page one read opens the item's page, even a retired one.
- The reader is [zxing-wasm](https://github.com/Sec-ant/zxing-wasm), vendored as
  `assets/vendor/zxing_reader.js` and `.wasm`. It reads every format ZXing knows,
  1D and 2D, since Andrew asked for any barcode. A page downloads it, about 1 MB, only
  where the scanner is, and the `.wasm` comes from our own assets. ID cards keep jsQR.
- Barcodes come from SAR Duty's copy, so an item added in D4H in the last 10 minutes is
  not found until the next sync.

## Labels

Print labels (#1224), on Equipment, prints a sheet of codes for items' barcodes, for team
admins on D4H and Records teams alike: it only ever becomes a barcode, which both take.
A new team inventorying its gear labels each item, then scans the label as it adds it.
"Label" is an item's own code; a "sticker" is a checklist's ([checklists.md](checklists.md)).

- **A label** is the code's QR code on the left, the code large beside it, and the team's
  name under it, Andrew's layout from his P-touch tests. The QR code holds the code and
  nothing else, so a scanner types what the label says
  ([DrawLabels](../lib/app/operation/draw_labels.ex), `priv/typst/item_labels.typ`, drawn
  as checklist stickers are by `DrawStickers.draw/4`).
- **The sheet** is one US Letter page of 30, 1 × 2⅝ in, 3 across and 10 down, where Avery
  5160 puts them, printed at actual size. The page names Avery 5520, the weatherproof
  laser stock of the same layout, for gear that lives in a truck (Gerry, 2026-12-14).
- **Prefix and first number.** The prefix is never blank: it keeps a run apart from the
  plain numbers a team may already have on its gear, as South Fraser does. The first
  print suggests the team's initials and a hyphen, "CR-", and the first free number from
  101; later ones carry on from the last run's prefix and number. The number keeps the
  width typed, so 0101 prints 0101 to 0130.
- **Print 30 labels reserves the codes** and downloads the PDF
  ([ReserveLabels](../lib/app/operation/reserve_labels.ex)). It takes the next 30 free
  codes, skipping any the team has reserved or any of its items has as a barcode, lost
  and retired too, ignoring case and spaces at the ends (`EquipmentItem.code_key/1`, a
  scan's own match). A reserved code is the team's until an item has it, printed or
  not, so cancelling the download keeps it. Each code is unique on the team in the
  database (`equipment_labels.code_key`), so two prints never share one.
- **Printed** lists each run, newest first: its range, date, who printed it, and how
  many of its codes are on items now, with Download again, which draws the same codes.
- **One rule for a barcode** ([EquipmentItem.claim_code/3](../lib/app/model/equipment_item.ex)):
  a code can't go on an item while another of the team's items, of any status, has it,
  ignoring case and spaces at the ends. A free or reserved code can, and so can the
  item's own. Add item and Change item ask it as the person types and on save, through
  `SaveEquipmentItem.changeset/4`, and only for a barcode that changed, so an item that
  keeps a duplicate D4H gave it still saves. The error names the item: "Radio 4 has
  this barcode." A plain number like 1042 is a code like any other.
- Not here: printing to a P-touch, a CSV of codes, other sheet sizes, or a blank prefix.

## Equipment batches

A batch (#1224) is how a team loads a truck once: a crew records its compartments,
cases, and items on their phones in one shared draft, and a team admin reviews it and
sends it. On a D4H team only, behind Equipment batches on Features (Beta), off until a
team admin turns it on. [Contents checks](checklists.md) keep the truck right after.

- **Drafts are SAR Duty's until they're sent.** A batch starts at an item place, an item
  the team has, or a place it adds, and each draft is inside another draft, an item the
  team has, or the start ([EquipmentBatchTree](../lib/app/view_data/equipment_batch_tree.ex)).
  Moving one changes only its own parent, so everything inside goes with it. Drafts are
  never in `equipment_items`, and name D4H records by D4H's ids, so a refresh can't
  break one.
- **Who can change it.** The crew, members picked when it starts who can log in, and any
  team admin; each change checks them again
  ([ChangeEquipmentBatch](../lib/app/operation/change_equipment_batch.ex)). Only a team
  admin picks categories, reviews, sends, or recovers. Nobody changes a batch that is
  sending, and only a team admin one that needs attention.
- **One barcode, one item.** A draft claims its code through
  `EquipmentItem.claim_code/3`, like Add item, so a code on an item or on a draft in any
  batch is taken. Deleting or undoing the draft frees it.
- **An item found somewhere else is flagged, not moved.** D4H's API can't move an item, so
  the review lists it with both places, and a team admin moves it in D4H.
- **Photos wait in the file store**, with or without Files ([files.md](files.md)), and go
  only once the virus check has passed them.

### A batch's pages

Every page finds the batch through [BatchPages](../lib/web/batch_pages.ex), which 404s for
anyone outside it, checks them again before each event, and reads the batch again when
anyone changes it, so every phone shows what the others add.

- **Add batch**, on Equipment, takes a name, where it starts, and the members to ask.
  Equipment then lists Batches with their status: a draft opens where that person last
  worked, the rest open their results.
- **One place at a time** ([EquipmentBatchLive](../lib/web/live/equipment_batch_live.ex)),
  on a phone: what's directly inside, each with Open, and who has a branch open now
  ([EquipmentBatchPresence](../lib/web/equipment_batch_presence.ex)). It locks nothing.
  Mark packed helps the crew keep track, and a send doesn't need it: adding, moving, or
  deleting something in a packed item opens it again.
- **Save and open** is an add's first button, since a truck and a case are filled next.
  Save and scan more starts a run: a label, then a serial number or Skip, saves 1 item
  named by counting on from the last, with the one good tone. The camera gives every code
  in view: one the team printed is the label, whichever is read first, and when it can't
  tell, it asks for only one. A code it can't use stops
  the run until the person answers, so nothing half-read saves.
- **Choose categories** puts a run of like items on 1 row. It saves only the rows it
  showed, so an item scanned meanwhile is left as it is. D4H's groups aren't in the
  copy, so they're read when someone adds a category.
- **Review** shows everything a send adds, and stops when someone changes the batch until
  it's read again. **Results** follows the send, and finds what D4H never answered for.

### Sending a batch

[SendEquipmentBatch](../lib/app/operation/send_equipment_batch.ex) runs apart from the
page, one send to a batch at a time
([RunEquipmentBatch](../lib/app/operation/run_equipment_batch.ex)):

1. It claims the batch as it was reviewed, by its `version` and a `fingerprint` of what
   the review showed from the copy.
2. It reads all of the team's equipment from D4H and copies it, then checks the batch
   against it: a code on a new item, a category renamed, a place gone. If that changes
   what the review showed, or D4H can't be read whole, nothing is sent.
3. It adds the new place, groups, and categories its items need, using a place or group
   D4H already has by that name, as when another batch added it first. Then the items from
   the outside in, each inside the id D4H gave its parent, with its `quantity`, which D4H
   takes on an add only. Then each photo, by its item's id, the first as its picture.
   Every write is its own change set ([change-sets.md](change-sets.md)).
4. The first setup or item D4H refuses, or doesn't answer for, stops the rest of the
   items. A photo that doesn't go stops nothing. The batch then needs attention, and what
   D4H has never changes here again.

**Nothing is sent twice by guessing.** A 4xx is a refusal, so the item is fixed, reviewed,
and sent with what's left. With no answer D4H may have it, so it can't be sent until a
team admin finds it ([RecoverEquipmentBatch](../lib/app/operation/recover_equipment_batch.ex)):
D4H is read again, and the item is the one it has now, first seen after the send began, in
the same place under the same name or with its barcode; or, with none, the team admin says
it's missing. A photo is sent again only when D4H's files on its item don't have one with
its title, "Radio 5 · Photo 1"
([RetryBatchPhoto](../lib/app/operation/retry_batch_photo.ex)). A send whose process died
is settled from its change set rows the next time anyone opens the batch.

## Changing an item on a D4H team

A team admin on a D4H team changes an item's status, barcode, and notes from Change item
in its Actions (`/equipment/:id/edit`, decided 2026-10-29, notes with #1149). D4H's
`PATCH /equipment/<id>` takes only those, `isCritical`, `isMonitor`, and custom fields
(spec 2026-10-29). So name, type, place, brand, model, serial, and expiry change in D4H,
and the form says so.

- **Status** is In service, Unserviceable, or Lost, on both kinds of team. D4H's PATCH
  has no `RETIRED`, and setting a retired item In service leaves its retired date and
  reason behind, so a retired item's form has no Status and a save never changes it,
  even from a form opened before the retire. A save that changes the status first reads
  the item from the service (`D4H.fetch_equipment_item/2`), and leaves the status out
  when the service has it retired though the copy doesn't know yet. A save whose only
  change was that status sends nothing. [Retire and return](#retire-and-return) does
  what Status can't.
- **Barcode** is what a scan matches ([Scanning barcodes](#scanning-barcodes)), so
  giving an item one here makes it scannable after the next sync. One another item has
  is refused ([Labels](#labels)).
- **Notes** keep their line breaks, and show on the item's page after Serial number.
  Emptying the box clears them, sent as null. History says "Notes changed", never what
  they say.
- Saving is one `update_equipment_item` row naming only what changed, through
  [SaveEquipmentItem](../lib/app/operation/save_equipment_item.ex) and ApplyEdit
  (`ApplyEdit.d4h_takes?/1`).
- **Add item** (#1149): D4H's `POST /equipment` adds an item, so Equipment shows Add item
  on D4H teams too. The form says D4H takes changes to status, barcode, and notes later,
  so the team admin checks the rest now. It has Name, Category, Brand, Model, Where it
  is, Barcode, Serial number, Expires, and Notes, and no Type or Status: D4H takes the
  type from the category and adds every item In service. Category is required, as D4H
  needs a kind (the app's category) and the category D4H files it under, `kindId` and
  `categoryId`, both from the copy's kinds. Its choices are the copy's, so a team has
  none until the first sync after this shipped. A blank field isn't sent, since D4H's add
  takes no null, and nor is the team as the place: D4H adds an item there when it names
  none. A brand or model is found or added by name, as on Records.
- **Add and start another** (#1193), on Add item on both kinds of team, adds the item as
  Add item does and opens the form again for the next one, as Log chore's Log and start
  another does. A team that buys 10 helmets adds them one after another, scanning each
  barcode as it's unboxed. The next form keeps Category, Brand, Model, Where it is, and
  Expires, and on Records Type and Status too. It clears Barcode, Serial number, and
  Notes, which belong to one item: a copied barcode is a duplicate waiting to happen. A
  number at the end of the name goes up by one, keeping leading zeros' width: "Helmet
  09" becomes "Helmet 10". A new place carries as its name, and the next save finds the
  one the first added. Focus goes to Barcode, so a scanner types straight into it. The
  form decides what carries over, with no checkboxes: one per field would add 8 controls
  to a form most people fill in once.
- **Delete item** is in Actions on both kinds of team (#1149): D4H's API deletes items.
  Its confirm counts the item's own files and checks, which go too, and says to retire the
  item instead to keep its history.

## Equipment settings

Equipment's Equipment settings button opens it (#1149), team admins only, with three
tabs: Brands and models (`/equipment/settings`), Item places
(`/equipment/settings/places`), and Categories (`/equipment/settings/categories`). Each
row names a record and its items, and opens its page: the items, then Rename and Delete
in Actions. A brand, model, or category counts every item with it, retired ones too,
since the service refuses deleting one any item has; a place counts its items in
service, as Equipment's Where does. The organization's brands, models, and categories show
with no actions, since only the organization changes them. Members open a brand's, a
place's, and a category's page too (#1250), from an item's page, with no Actions; the
brand and place pages drop their sidebar for them, since it held only Actions. Every
write is an `:edit` change set row through
[ApplyEquipmentListRows](../lib/app/operation/apply_equipment_list_rows.ex), which writes
the copy after each row that applied: the service answers with the one record it wrote,
and the sync doesn't watch these lists. A row that fails stops the rest, so a second try
plans from what changed.

- **Brands and models** lists each brand with its models, "APX 900 (2), APX 6000
  (unused)", so APX 900 comes before APX 6000. A brand's page
  (`/equipment/brands/:id`) has its models, each opening [its page](#a-models-page), and
  its items. The item page's Brand links there.
- **Rename** fixes a typo on every item at once. Renaming onto another brand's name,
  ignoring case, merges into it: the form says what saving moves and deletes, and the
  button says Merge brands. The merge goes only into the brand the warning named, so a
  form opened before someone else's change warns again instead of merging elsewhere
  (`warned_id`). A model renamed onto another model of its brand merges the same way, and
  lands on the page of the model that stays.
- **The merge** differs by service. D4H's brand merge moves the models over as they are,
  leaving two of one name, so on D4H each shared model merges into the other brand's
  first, then the brand (AS3, tried on South Fraser 2026-12-07). Records' brand merge
  joins them itself, and refuses a model merge across brands, so it gets the brand merge
  alone ([ChangeEquipmentBrand](../lib/app/operation/change_equipment_brand.ex)).
- **Delete** is always in Actions, except on what the organization owns. With items, it
  asks nothing and says why in an error: how many items, and what to do first
  (`EquipmentSettings.in_use_text/3`).
- **Delete brand** goes only while no item has it, and takes its unused models first,
  since both services refuse a brand with models.
- **Item places** are D4H's equipment locations: Rename and Delete only. Neither service
  merges places, so a name another place has is refused. A place goes only with no item
  of any status in it.
- **Categories** are D4H's kinds, with their type. Both kinds of team rename and delete
  their own, and a name another category has, the organization's included, is refused.
  A category goes only with no item at all, retired ones too, since D4H refuses deleting
  a kind an item has. Add category is on Records teams only: D4H files each kind under a
  category group SAR Duty doesn't copy, so a D4H team adds them in D4H, and the tab says
  so, as Brands and models says to set an item's brand and model there. On South Fraser, the organization's 235 kinds stay read-only, and its 52 are its
  own (AS13, 2026-12-07).

## Retire and return

Retire item and Return to service are in an item's Actions on both kinds of team
(#1149), as D4H's `POST /equipment/<id>/retire`, through
[RetireEquipmentItem](../lib/app/operation/retire_equipment_item.ex).

- **Retire item** (`/equipment/:id/retire`) takes Retired on, today or earlier, as the
  day's start on the team's clock; an optional Reason from the team's D4H list, copied
  by the sync; and an optional note, which goes to D4H's status history, never the
  item's Notes. D4H moves the item to the team, and every item inside it, at any depth,
  out to the team, where they keep their status. The page warns of that when something
  is inside, and on every item that the retire deletes its open repairs, which D4H
  does. SAR Duty Records keeps no repairs yet, so has none to delete.
- **Return to service** is D4H's unretire: In service, still with the team, with the
  date and reason cleared. A confirm comes first.
- A retired item's page says Retired on and Reason, and its Where reads "No location".
- Each is one `retire_equipment_item` or `return_equipment_item` row. The sync then
  copies the item back, and its own write isn't recorded again as a change seen in D4H.

## History

An item's History tab, `/equipment/:id/history` (#1014), lists Change item and Change
fields saves, with what each field became, and each retire, with its date, reason, and
note, and return to service, beside what the refresh saw change in D4H: name, category,
status, a move, custom fields, and costs. Its use on activities stays on
its Activities tab. See [change-history.md](change-history.md).

## Teams on SAR Duty Records

Records serves D4H's equipment endpoints (its `Docs/api.md`), so a Records team gets the
same pages, templates, "Add equipment", "Add item", and "Delete item". It also has nowhere
else to keep its items, so its Change item has every field
([EquipmentItemFormLive](../lib/web/live/equipment_item_form_live.ex),
[SaveEquipmentItem](../lib/app/operation/save_equipment_item.ex)). Each change is an
`:edit` change set row, as for members ([records.md](records.md)).

- The form has a name, type (equipment, vehicle, or supply), status (not Retired), brand,
  model, category, where it is, barcode, serial, expiry, and notes. An item's type is set
  directly, which only Records takes. Category is required (#1149), from the team's
  categories; a team with none adds one in Equipment settings first.
- **Where it is**: No location, one of the places items already sit in, inside another
  item, with a member, or a new place by name. The adapter finds a location with that
  title, ignoring case, or adds it, so a retry never makes a second. An item cannot go
  inside itself or anything inside it; the form leaves those out and Records refuses
  them too.
- Deleting an item takes its usages. Records refuses one with items inside it, and the
  page shows that. Retiring keeps its history, with Retire item as on D4H teams: the
  form's Status has no Retired.

## Still to come from #271

- Moving an item. Check-out stays in D4H for now.
- Checklists, which live in SAR Duty since D4H's API can't create inspections (#407):
  being built, see [checklists.md](checklists.md).
