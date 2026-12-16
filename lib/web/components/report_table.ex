defmodule Web.Components.ReportTable do
  @moduledoc """
  A report's rows (#768), each cell drawn by its column's format (App.Report.Formats,
  #804): a member, an activity, an item, a qualification, and a group link to their
  pages, or are their names; a date, hours, and numbers go through Service.Format. A
  check's date, and a problem's, opens the check while the team has checklists (#1241).
  A report with `totals` ends in a Total row.
  """
  use Web, :function_component

  import Web.Components.A
  import Web.Components.Columns
  import Web.Components.CopyButton
  import Web.Components.Email
  import Web.Components.Phone
  import Web.Components.Table

  alias App.Model.Team
  alias App.Report.Runner
  alias App.Report.Value
  alias Service.Format
  alias Web.Components.OpenInMaps

  attr :id, :string, required: true
  attr :result, App.Report.Result, required: true
  attr :records, :map, required: true, doc: "from App.ViewData.ReportRecords.load/3"
  attr :team, :any, required: true
  attr :now, :any, required: true
  attr :sorts, :map, default: %{}, doc: "each sortable column's sorts by index (App.Report.View)"
  attr :sort, :string, default: nil, doc: "the rows' sort"
  attr :path_fn, :any, default: nil, doc: "for a sortable header, as `<.table>` takes it"
  attr :maps_app, :string, default: "google", doc: "the viewer's maps_app, for a place"

  def report_table(assigns) do
    assigns =
      assign(assigns,
        rows: rows(assigns.result, checks(assigns.result, assigns.team)),
        columns: Enum.with_index(assigns.result.columns),
        kind?: Enum.any?(assigns.result.columns, &(&1[:format] == "marker"))
      )

    ~H"""
    <.table
      id={@id}
      rows={@rows}
      row_id={&"#{@id}-#{&1.key}"}
      class="table-striped"
      sort={@sort}
      path_fn={@path_fn}
    >
      <:col
        :let={row}
        :for={{column, i} <- @columns}
        label={label(column, @records)}
        align={align(column)}
        sorts={@sorts[i]}
      >
        <.report_cell
          id={"#{@id}-#{row.key}-#{i}"}
          maps_app={@maps_app}
          value={Enum.at(row.cells, i)}
          column={column}
          total={row.total}
          check={row.check}
          first={i == 0}
          records={@records}
          team={@team}
          now={@now}
          kind_column={@kind?}
        />
      </:col>
    </.table>
    """
  end

  defp rows(result, checks) do
    rows =
      result.rows
      |> Enum.zip(checks)
      |> Enum.with_index()
      |> Enum.map(fn {{cells, check}, i} ->
        %{key: i, cells: cells, check: check, total: false}
      end)

    if result.totals,
      do: Enum.concat(rows, [%{key: "total", cells: result.totals, check: nil, total: true}]),
      else: rows
  end

  # Each row's check, or nil for each while its page isn't there to open.
  defp checks(%{checks: [_ | _] = checks}, team) do
    if Team.checklists?(team), do: checks, else: Enum.map(checks, fn _ -> nil end)
  end

  defp checks(%{rows: rows}, _team), do: Enum.map(rows, fn _ -> nil end)

  @doc "A column's heading: its label, or the name of the record a pivot column is for."
  def label(%{label: nil, pivot_type: {:record, kind}, pivot: id}, records),
    do: records |> Map.get(kind, %{}) |> Map.get(id) |> record_text()

  def label(%{label: label}, _records), do: label

  defp record_text(nil), do: ""
  defp record_text(%{name: name}), do: name
  defp record_text(%{title: title}), do: title

  defp align(%{type: type}) when type in [:number, :hours, :km, :money], do: "right"
  defp align(_column), do: nil

  attr :id, :string, required: true
  attr :maps_app, :string, required: true
  attr :value, :any, required: true
  attr :column, :map, required: true
  attr :total, :boolean, required: true
  attr :check, :any, required: true, doc: "the row's check as `{item_id, check_id}`, or nil"
  attr :first, :boolean, required: true
  attr :records, :map, required: true
  attr :team, :any, required: true
  attr :now, :any, required: true
  attr :kind_column, :boolean, required: true, doc: "whether a column shows the activity's kind"

  defp report_cell(%{total: true, first: true, value: nil} = assigns),
    do: ~H"<strong>Total</strong>"

  defp report_cell(%{total: true} = assigns),
    do: ~H"<strong>{value_text(@value, @column, @team)}</strong>"

  defp report_cell(%{value: nil} = assigns), do: ~H""

  defp report_cell(%{column: %{cell: :check}, check: {item_id, check_id}} = assigns) do
    assigns =
      assign(assigns,
        path: ~p"/teams/#{assigns.team}/equipment/#{item_id}/checks/#{check_id}",
        text: date_text(assigns)
      )

    ~H"<.a navigate={@path}>{@text}</.a>"
  end

  defp report_cell(%{column: %{type: {:record, kind}, format: "text"}} = assigns) do
    assigns =
      assign(assigns, text: assigns.records |> get_in([kind, assigns.value]) |> record_text())

    ~H"{@text}"
  end

  defp report_cell(%{column: %{type: {:record, :member}, format: "card"}} = assigns) do
    assigns = assign(assigns, record: get_in(assigns.records, [:member, assigns.value]))

    ~H"""
    <.member_cell
      :if={@record}
      member={@record}
      team={@team}
      standing={@records.standings[@record.id]}
      path={~p"/teams/#{@team}/members/#{@record.id}/card"}
    />
    """
  end

  defp report_cell(%{column: %{type: {:record, kind}}} = assigns) do
    assigns = assign(assigns, kind: kind, record: get_in(assigns.records, [kind, assigns.value]))

    ~H"""
    <.record_cell
      :if={@record}
      kind={@kind}
      record={@record}
      records={@records}
      team={@team}
      now={@now}
      kind_column={@kind_column}
    />
    """
  end

  defp report_cell(%{column: %{format: "marker"}} = assigns),
    do: ~H"""
    <span class={["marker", "marker-#{@value}"]}>{value_text(@value, @column, @team)}</span>
    """

  defp report_cell(%{column: %{type: :date, format: "date"}} = assigns),
    do: ~H"<.date_cell value={@value} timezone={@team.timezone} />"

  defp report_cell(%{column: %{type: :date, format: "days_ago"}} = assigns),
    do: ~H"{date_text(assigns)}"

  # Contact details draw as on a member's page (#827).
  defp report_cell(%{column: %{cell: :email}} = assigns),
    do: ~H"<.email id={@id} email={@value} />"

  defp report_cell(%{column: %{cell: :phone}} = assigns),
    do: ~H"<.phone id={@id} phone={@value} call_and_text />"

  defp report_cell(%{column: %{cell: :link}} = assigns),
    do: ~H"<.a id={@id} href={@value} external>{@value}</.a>"

  defp report_cell(%{column: %{cell: :address}} = assigns) do
    ~H"""
    <.copy_button
      text={@value}
      id={@id}
      value={OpenInMaps.one_line(@value)}
      label="Copy address"
    />
    """
  end

  defp report_cell(%{column: %{type: :photo}} = assigns) do
    assigns =
      assign(assigns,
        src: Web.MemberPhoto.report_path(assigns.team, assigns.value),
        path: ~p"/teams/#{assigns.team}/members/#{assigns.value.member_id}/card"
      )

    ~H"""
    <.link id={@id} navigate={@path} class="photo-thumb">
      <img :if={@src} src={@src} alt="Photo" loading="lazy" />
      <span :if={!@src}>No photo</span>
    </.link>
    """
  end

  # A place opens in the viewer's maps app, as on the activity's page.
  defp report_cell(%{column: %{type: :place}} = assigns) do
    assigns = assign(assigns, url: OpenInMaps.url(assigns.maps_app, assigns.value, nil, nil))

    ~H"""
    <.a id={@id} href={@url} external>{value_text(@value, @column, @team)}</.a>
    """
  end

  defp report_cell(assigns), do: ~H"{value_text(@value, @column, @team)}"

  defp date_text(%{column: %{format: "days_ago"}} = assigns),
    do: Format.days_ago(assigns.value, assigns.now, assigns.team.timezone)

  defp date_text(assigns), do: value_text(assigns.value, assigns.column, assigns.team)

  attr :kind, :atom, required: true
  attr :record, :map, required: true
  attr :records, :map, required: true
  attr :team, :any, required: true
  attr :now, :any, required: true
  attr :kind_column, :boolean, required: true

  defp record_cell(%{kind: :member} = assigns),
    do:
      ~H"<.member_cell member={@record} team={@team} standing={@records.standings[@record.id]} />"

  defp record_cell(%{kind: :activity} = assigns),
    do: ~H"<.activity_cell activity={@record} team={@team} now={@now} kind={!@kind_column} />"

  defp record_cell(%{kind: :item} = assigns), do: ~H"<.item_cell item={@record} team={@team} />"

  defp record_cell(%{kind: :qualification} = assigns),
    do: ~H"<.qualification_cell qualification={@record} team={@team} />"

  defp record_cell(%{kind: :group} = assigns),
    do: ~H"<.group_cell group={@record} team={@team} />"

  attr :value, Value, required: true
  attr :id, :string, required: true
  attr :name, :string, required: true, doc: ~s(the form's name for it, such as "values[year]")

  @doc """
  A value picked when the report runs (App.Report.Value): a menu for a year or a choice,
  a date box for a date, and a text box for the rest. A period is a menu, with From and
  To after it on Pick dates (#1137).
  """
  def report_value(%{value: %Value{kind: :period}} = assigns) do
    assigns = assign(assigns, boxes: date_boxes(assigns.name, assigns.id, assigns.value))

    ~H"""
    <.input
      type="select"
      id={@id}
      name={@name}
      value={Value.param(@value)}
      label={@value.label}
      options={period_lines(@value.choices)}
    />
    <.input
      :for={box <- @boxes}
      type="date"
      id={box.id}
      name={box.name}
      value={box.value}
      label={box.label}
      min={box.min}
      max={box.max}
    />
    """
  end

  def report_value(%{value: %Value{kind: kind}} = assigns) when kind in [:year, :choice] do
    ~H"""
    <.input
      type="select"
      id={@id}
      name={@name}
      value={Value.param(@value)}
      label={@value.label}
      options={@value.choices}
    />
    """
  end

  def report_value(%{value: %Value{kind: :date}} = assigns) do
    ~H"""
    <.input type="date" id={@id} name={@name} value={Value.param(@value)} label={@value.label} />
    """
  end

  def report_value(assigns) do
    ~H"""
    <.input
      type="text"
      id={@id}
      name={@name}
      value={Value.param(@value)}
      label={@value.label}
      phx-debounce="400"
    />
    """
  end

  @doc """
  A period's choices with a line between Pick dates, the last days and months, and the
  years, for a select (#1137).
  """
  def period_lines(choices) do
    choices
    |> Enum.chunk_by(&line_group/1)
    |> Enum.intersperse([:hr])
    |> Enum.concat()
  end

  defp line_group({_label, value}) do
    case Service.Period.kind(value) do
      kind when kind in [:days, :months] -> :last
      kind -> kind
    end
  end

  @doc """
  The From and To boxes for a period on Pick dates (#1137), named
  `name[_dates][from]` beside the menu's `name`, or none on any other choice.
  `fold_dates/1` turns them back into the period.
  """
  def date_boxes(name, id, %Value{kind: :period, value: value}),
    do: date_boxes(name, id, Service.Period.parse_dates(value))

  def date_boxes(_name, _id, nil), do: []

  def date_boxes(name, id, {first, last}) do
    base = boxes_name(name)

    [
      %{
        id: "#{id}-from",
        name: "#{base}[from]",
        label: "From",
        value: first,
        min: nil,
        max: last
      },
      %{id: "#{id}-to", name: "#{base}[to]", label: "To", value: last, min: first, max: nil}
    ]
  end

  # "values[when]" boxes as "values[_dates][when]", so a form's values keep one key each.
  defp boxes_name(name) do
    case Regex.run(~r/\A(.*)\[([^\[\]]+)\]\z/, name) do
      [_, prefix, key] -> "#{prefix}[_dates][#{key}]"
      nil -> "_dates[#{name}]"
    end
  end

  @doc """
  A form's values with From and To folded into their period (#1137): a change to either
  replaces the picked dates, but one left empty, or From after To, changes nothing. A
  menu moved off Pick dates keeps its new choice.
  """
  def fold_dates(%{"_dates" => boxes} = values) when is_map(boxes) do
    Enum.reduce(boxes, Map.delete(values, "_dates"), fn {name, box}, acc ->
      case boxes_dates(acc[name], box) do
        nil -> acc
        dates -> Map.put(acc, name, dates)
      end
    end)
  end

  def fold_dates(values), do: values

  defp boxes_dates(picked, %{"from" => from, "to" => to}) do
    dates = "#{from}..#{to}"
    if Service.Period.kind(picked) == :dates and Service.Period.kind(dates) == :dates, do: dates
  end

  defp boxes_dates(_picked, _box), do: nil

  @doc "A cell as plain text: a record's name, or `value_text/3`."
  def cell_text(nil, _column, _records, _team), do: ""

  def cell_text(id, %{type: {:record, kind}}, records, _team),
    do: records |> Map.get(kind, %{}) |> Map.get(id) |> record_text()

  def cell_text(value, column, _records, team), do: value_text(value, column, team)

  @doc "A value as text, as a cell shows it."
  def value_text(nil, _column, _team), do: ""
  def value_text(_photo, %{type: :photo}, _team), do: ""
  def value_text(value, %{type: :hours, format: "hours"}, _team), do: Format.tenths(value / 60)
  def value_text(value, %{type: :hours}, _team), do: Format.duration(value)
  def value_text(value, %{type: :km}, _team), do: Format.km(value)
  def value_text(value, %{type: :money}, _team), do: Format.money(value)
  def value_text(value, %{type: :number}, _team), do: Format.number(value)

  def value_text(value, %{type: :date, format: "date_long"}, team),
    do: Format.date_long(value, team.timezone)

  def value_text(value, %{type: :date, format: "date_time"}, team),
    do: Format.datetime_short(value, team.timezone)

  def value_text(value, %{type: :date, format: "month"}, team),
    do: Format.month_year(value, team.timezone)

  def value_text(value, %{type: :date, format: "time"}, team),
    do: Format.time_short(value, team.timezone)

  def value_text(value, %{type: :date}, team), do: Format.date_short(value, team.timezone)
  def value_text(true, %{type: :bool}, _team), do: "Yes"
  def value_text(false, %{type: :bool}, _team), do: "No"
  def value_text(value, %{type: :list}, _team), do: Enum.join(value, ", ")

  def value_text(value, %{type: :choice, choices: choices}, _team),
    do: Runner.choice_label(choices || [], value)

  def value_text(value, %{type: :month}, _team), do: Runner.month_name(value)
  def value_text(value, %{type: :quarter}, _team), do: "Q#{value}"
  def value_text(value, %{type: :day}, _team), do: Format.date_short(value)
  def value_text(value, %{type: :weekday}, _team), do: Runner.weekday_name(value)
  def value_text(value, %{type: :hour}, _team), do: Runner.hour_text(value)
  def value_text(value, %{type: :place}, _team), do: String.replace(value, ",", ", ")
  def value_text(value, _column, _team), do: to_string(value)
end
