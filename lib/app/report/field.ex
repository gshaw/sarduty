defmodule App.Report.Field do
  @moduledoc """
  A field a report can read, from App.Report.Catalog.

  - `type`: `:text`, `:number`, `:hours` (minutes, shown as hours), `:km`, `:money` (dollars), `:date` (a
    UTC time shown as the team's date), `:bool`, `:list` (titles), `:choice` (one of
    `choices`), or `{:record, kind}` for a record the cell links to: `:member`,
    `:activity`, `:item`, `:qualification`, or `:group`. `:place` is a latitude and
    longitude, "49.3,-123.1" (#827), compared only with is null.
  - `column`: its column in the subject's rows. A record field's `column` is the text it
    sorts and compares by, and `id_column` the record's id.
  - `parent`: for a field that names a parent record, such as attendance's `member`, the
    parent's name in the subject.
  - `args`: what a field takes in brackets, each `:days` (a whole number), `:period` (a
    filter's period: `'all'`, a year, or `'90d'`), `:tag` (a tag's title, or `'all'`), or
    `:group` (a group's title, or `'all'`). A period, a tag, or a group can be a picked
    value, as in `on_team(:when)` (#784); a picked group is its id.
  - `sql` builds a field from its args, or from none: `fn table, args, context -> {sql,
    params}`.
  - `query` is a rule's own query of the ids it keeps, `fn context, args -> query`: the
    field is `id IN (that query)`, true or false, so the rule stays in its home (#784).
  - `choices`: `fn context -> [{label, value}]`: what a `choice` field holds, or the
    titles a `list` field can include. A value picked for the field offers them.
  - `shown`: `fn context -> boolean`, whether the team, and the viewer, may read it, or
    nil for always. A field they may not read is no field to them, and an option, sort,
    or search that reads one drops out of the page (#784).
  - `hidden_choices`: `fn context -> [value]`, the values of a `choice` the viewer may
    not see, which `choices` leaves out for them. An option that compares with one drops
    out of the page, as Away does for members (#784).
  - `cell`: how its column draws, when not as its type: `:activity_kind` is the kind's
    coloured marker, and the Activity cell beside it leaves its own out (#784); `:email`,
    `:phone`, and `:address` draw as a member's page does, with Copy, Call and Text, and
    Open in maps (#827); `:link` opens the link it holds; `:html` is HTML, such as an
    activity's description, read back as its text (Service.DescriptionHTML.text/1);
    `:check` is a date that opens its row's check, whose source selects `check_id` and
    `equipment_item_id` (#1241).
  """

  @enforce_keys [:name, :label, :type]
  defstruct [
    :name,
    :label,
    :type,
    :about,
    :column,
    :id_column,
    :parent,
    :sql,
    :query,
    :choices,
    :shown,
    :hidden_choices,
    :cell,
    # A D4H custom field's def (App.Report.CustomFields), for a field named in backticks.
    :custom,
    args: [],
    hidden: false
  ]
end
