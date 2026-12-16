# Change sets

Every write SAR Duty makes to D4H is a change set (#174, step 1). A change set is a list
of D4H edits with what proposed them (`source`: the door, which is
[Take attendance](taking-attendance.md), a group rule, or a team admin's edit,
among others), one row per D4H record, and D4H's answer for each row. They live in
`change_sets` and `change_set_rows`
([ChangeSet](../lib/app/model/change_set.ex),
[ChangeSetRow](../lib/app/model/change_set_row.ex)).

[ApplyChangeSet](../lib/app/operation/apply_change_set.ex) is the only module that calls
D4H's write functions, and
[a test](../test/app/operation/apply_change_set_test.exs) fails if anything else does. A
new kind of write is a new row action there, not a new call from a page or an operation.

- **Propose, then apply.** A caller builds the rows with `ChangeSet.propose!/2` and hands
  the set to `ApplyChangeSet.call/4`. Take attendance and group rules propose and apply in one
  click, since each has its own review page first. Old sets from the removed Import
  attendance page keep their source, `attendance_import` (#424).
- **AI agents' sets are old rows only** (#627). Until 2026-10-26 an agent connected
  through MCP proposed attendance changes, activity tags, and chores as source `agent`,
  and they waited under Proposed changes for a team admin to send (#216, #595). The MCP
  is read-only now and that page is gone; the `agent` source stays for the rows already
  saved. Their chore proposals were deleted (2026-10-28), and MCP went in #1087.
- **An edit is a set of one row** (source `edit`): a team admin changing one record of
  a team on SAR Duty Records ([records.md](records.md)), a group or who is in it on
  any team ([group-rules.md](group-rules.md#groups-kept-by-hand-546)), an activity's,
  member's, or equipment item's custom fields on any D4H team, from its Change fields
  page ([custom-fields.md](custom-fields.md#changing-them)), a member's details on any
  D4H team, from Change member ([members.md](members.md#changing-a-members-details)), or
  an item's status, barcode, and notes, from Change item, and adding, deleting,
  retiring, and returning items
  ([equipment.md](equipment.md#changing-an-item-on-a-d4h-team)). Adding or
  removing many members from the Members list (#547) is one `edit` set with a row each,
  applied by SetGroupMembers, not ApplyEdit.
  [ApplyEdit](../lib/app/operation/apply_edit.ex) proposes and applies it in one step,
  then runs the sync so the next page shows the change. A group's row skips the sync:
  its caller writes the copy, as group rules do. The row names only the fields
  that changed, with their old values. Edits don't read D4H first, but for an item save
  that changes its status, which reads the item to keep a retired one's status put.
- **A team's own fields are an `edit` set** (#1056 step 4), on D4H and Records alike,
  sent with `ApplyEdit.call_rows/4`: `create_custom_field`, `update_custom_field`
  (settings, archive and restore, and order), `delete_custom_field`,
  `create_custom_field_option`, `update_custom_field_option` (a choice is archived,
  never deleted), and `create_resource_bundle`. A new bundle's row goes first, and the
  field's row says `created_in_set` and gets the bundle's id as it applies; if the
  bundle fails, the field is not sent. Change order is one set with a row for each
  field that moved. Each applied row keeps D4H's answer in `answer`, which is never
  stored, and the caller writes the copy from it with no sync. See
  [custom-fields.md](custom-fields.md#adding-and-changing-fields).
- **The team's own field values are an `edit` set of one row** (#1056 step 5),
  `update_team` with only `custom_values`, sent as `PATCH /teams/{id}` from Change
  fields on General. D4H's PATCH takes nothing else about the team here. The caller
  writes the copy with what it sent, with no sync, since the sync never reads them. See
  [custom-fields.md](custom-fields.md#fields-on-the-team-itself).
- **A check's status write is a set of one row** (source `checks`, #407): a check that
  found a problem and asked to take the item out sends Unserviceable, and a team admin's
  Mark fixed and return to service sends In service, each an `update_equipment_item`
  row with only `status`, through `ApplyEdit.call_row/5`. Each reads the item from D4H
  first, under the item's lock, and sends only while D4H has it In service, or
  Unserviceable for the return. History names it "SAR Duty (checks)", and the sync that
  copies it back records nothing more. See [checklists.md](checklists.md).
- **A member's own edit is a set of one row** (source `member`, #156): a member
  changing their address or emergency contacts from their page, applied at once. See
  [members.md](members.md).
- **A member's reply is a set of one row** (source `member`, #444): I'll be there marks
  their existing attendance row attending with the activity's times, and Can't make it
  marks it absent ([ReplyToActivity](../lib/app/operation/reply_to_activity.ex)). It
  never adds a row, since being invited means D4H has one, and it refuses once the
  activity starts. It applies at once and updates the copy, with `replied_at`. A reply
  from a reminder's link needs no login, so its set has no user.
- **Equipment on an activity is a set too** (source `equipment`, #271): adding items
  from the activity's "Add equipment" page, or removing one. A template's items and tags
  go the same way, with its tags as one `set_activity_tags` row (#162). It applies at
  once. A template's field values go before it, as Change fields sends them: one
  `update_activity` row with only `custom_values`, source `edit` (#307). See [equipment.md](equipment.md) and [templates.md](templates.md).
- **An activity's tags are a set of one row** (source `tags`, #323): its hours choice
  and other tags from its "Change tags" page, as one `set_activity_tags` row with the whole
  list, applied at once. On D4H the page offers the form only for a draft: D4H refuses
  tags on a published activity with a 409 (#358). SAR Duty Records takes them.
- **Adding members to an activity is a set** (#564): one `create_attendance` row per
  member, with status `REQUESTED` rather than `ATTENDING`, applied at once by
  [InviteMembers](../lib/app/operation/invite_members.ex). Its source is `invite` from
  the activity's Add members page, which history names "Add members", and `template`
  for a template's groups (#162). From the start, until it's published, Add members
  sends `ATTENDING` with the activity's times instead (#766), as Take attendance adds a
  walk-in; a template still refuses a started activity. It refuses one the copy says is
  published. Then it writes the rows D4H took to the copy, as `ReplyToActivity` does,
  so the page shows them before the next refresh.
- **Removing members from an activity is a set** (source `remove`, #704): one
  `delete_attendance` row for each row a checked member has, since D4H allows two
  (#520), applied at once by [RemoveMembers](../lib/app/operation/remove_members.ex)
  from Remove from the activity, a step of its Members tab. Each row keeps its own status from the copy,
  and the applier skips one D4H has changed since; a row D4H has deleted already is
  done. Before the start, on a draft only. The copy loses the rows D4H deleted, and a
  signed up member with an email and no row left gets the team admin's message, which is
  also the rows' reason. A team admin who told them already can send no email, as an
  exception; the message is then optional, kept for History when there is one.
- **Changing attendance on the Members tab is a set** (source `change_attendance`,
  #766): one per press, applied at once by
  [ChangeAttendance](../lib/app/operation/change_attendance.ex), from the start until
  it's published. Attended is an `update_attendance` row for the member's row with the
  activity's times, Absent one for each row not absent, and Remove a `delete_attendance`
  row for each row. Each keeps its status from the copy, as the tab showed it, so the
  applier skips one D4H has changed since. History names it "Change attendance". No
  email.
- **Chores are a set per event** (source `chores`, #341): a team admin's decision on a
  chore makes or rebuilds its chore category's D4H event for the month. A new event's
  set creates the activity, then its attendance: those rows say `created_in_set` and get
  the new activity's id as they apply, in order. Its rows also delete attendance
  (`delete_attendance`) and publish (`publish_activity`). D4H is read for ids only; SAR
  Duty owns the event. See [chores.md](chores.md).
- **A safety report is a set per accept or change** (source `safety_reports`, #1152):
  accepting creates the report, attaches each photo or PDF as a document, and approves
  it, the rows after create saying `created_in_set`. Changing an accepted one unapproves,
  updates only what changed, and approves again. A row that fails stops the rest. See
  [safety-reports.md](safety-reports.md).
- **A certificate is a set of two rows** (source `certificates`, #493): a member's
  certificate a team admin accepts. `award_qualification` gives the award, then
  `attach_award_document` uploads the file to it (`D4H.upload_document/3`): that row says
  `created_in_set` and gets the new award's id as it applies. The file goes to the
  applier as `document:` and is never in a row. The set reads the member's awards first,
  and skips an award D4H has from the same qualification and day: D4H's API can't remove
  an award, so a second would stay. A failed upload is sent again on the same award.
- **A whiteboard note is a set of one row** (source `whiteboard`, #515): a team admin's
  Post note (`create_whiteboard_note`), Change or Archive (`update_whiteboard_note`;
  Archive sends `archivedAt` alone), or Delete (`delete_whiteboard_note`), from
  [SaveWhiteboardNote](../lib/app/operation/save_whiteboard_note.ex). Nothing is read
  first. The rows hold the note's fields, so a deleted note's text stays in its set. The
  operation then writes the local copy, and the sync's next head check reads it back.
  An organization's note is never sent.
- **An equipment batch is a set per write** (source `batches`, #1224): the place, groups,
  and categories its items need (`create_equipment_place`, `create_equipment_group`,
  `create_equipment_kind` with a `d4h_group_id`), each `create_equipment_item`, and each
  photo (`attach_equipment_photo`), one row to a set, since each names the id D4H gave
  the one before it. The photo goes to the applier as `photo:` and is never in a row.
  [SendBatchStep](../lib/app/operation/send_batch_step.ex) saves the batch's step as
  `sending`, with its row, before the call. D4H's answer then makes it added, refused (a
  4xx, or D4H was never asked), or unknown (a 5xx, a timeout, or a send whose process
  died), and a failed row carries its `%D4H.Error{}` in `answer` so the two are told
  apart. No set here is ever applied twice: what's refused or missing goes in a new set
  after a new review. History names it "SAR Duty (equipment batch)". See
  [equipment.md](equipment.md#equipment-batches).
- **D4H is read fresh before writing.** An attendance set reads the activity's rows and
  published flag. A row whose D4H status changed since it was proposed is skipped, not
  overwritten, and a create is skipped when D4H has a row for that member now, since D4H
  would count their hours twice. A member's reply is the exception: their latest tap
  wins over the status D4H has now, and only a row gone from D4H stops it. An equipment set reads the activity's usages instead,
  and skips an item D4H has on it now. A template's tag row is read just before it
  is planned. A `tags` set reads the activity's tags again and skips the row when they
  changed since the page opened. Group rows aren't checked; D4H treats a removed
  membership as gone already.
- **Each row records D4H's answer**: `applied` with the D4H record id (a create's new id),
  `failed` with D4H's error, or `skipped` with why. Writes don't retry. Applying the set
  again tries its proposed and failed rows once more.
- **`old_value` and `new_value`** hold what D4H had and what it gets, as JSON with string
  keys and times as ISO 8601 strings.
- **Local side effects stay with the caller.** Take attendance records no-shows and group rules
  update `group_members` from the rows that applied. Group rules and hand changes to a
  group log to `group_membership_changes`, which the group page shows.

Applied rows show on each member's, activity's, and equipment item's history page, beside
what the refresh saw change in D4H: see [change-history.md](change-history.md).

Still to come from #174: review settings per source, Oban for big sets, and undo.
