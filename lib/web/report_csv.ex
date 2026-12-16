defmodule Web.ReportCSV do
  @moduledoc """
  A report's rows as CSV (#768): the same rows and columns as its page, unformatted, for a
  spreadsheet or an agent. A record is its name, a date the team's day as 2026-03-01, or
  2026-03-01 18:12 on the team's clock with `format … as date_time` (#1241), hours a decimal, a choice its label, and a list its titles split by semicolons. A place
  is two columns, Latitude and Longitude, which mapping apps read (#827).
  """

  alias App.Report.Result
  alias App.Report.Runner
  alias Web.Components.ReportTable

  @doc "The CSV text for `result`, with a header row, and a Total row when it has one."
  def build(%Result{} = result, records, team),
    do: result |> table(records, team) |> Enum.map_join("", &line/1)

  @doc """
  The header row, then each row, then a Total row when it has one, each cell as text, in
  `team`'s time zone. A photo is a link to it, or blank for none (#1177).
  """
  def table(%Result{} = result, records, team) do
    header = Enum.flat_map(result.columns, &header(&1, records))
    rows = Enum.map(result.rows, &row(&1, result.columns, records, team))
    totals = if result.totals, do: [total_row(result, records, team)], else: []
    [header | rows] ++ totals
  end

  defp header(%{type: :place}, _records), do: ["Latitude", "Longitude"]
  defp header(column, records), do: [safe(ReportTable.label(column, records) || "")]

  defp total_row(result, records, team) do
    [first | rest] = row(result.totals, result.columns, records, team)
    [if(first == "", do: "Total", else: first) | rest]
  end

  defp row(cells, columns, records, team) do
    cells
    |> Enum.zip(columns)
    |> Enum.flat_map(fn {value, column} -> cells(value, column, records, team) end)
  end

  # Numbers as stored, never quoted as a formula: a longitude starts with a minus.
  defp cells(nil, %{type: :place}, _records, _team), do: ["", ""]

  defp cells(value, %{type: :place}, _records, _team),
    do: value |> String.split(",", parts: 2) |> Enum.map(&String.trim/1)

  defp cells(value, column, records, team), do: [text(value, column, records, team)]

  defp text(nil, _column, _records, _team), do: ""

  defp text(id, %{type: {:record, kind}}, records, _team),
    do: records |> Map.get(kind, %{}) |> Map.get(id) |> record_text() |> safe()

  defp text(value, %{type: :date, format: "date_time"}, _records, team),
    do: value |> DateTime.shift_zone!(team.timezone) |> Calendar.strftime("%Y-%m-%d %H:%M")

  defp text(value, %{type: :date}, _records, team),
    do: value |> DateTime.shift_zone!(team.timezone) |> DateTime.to_date() |> Date.to_iso8601()

  defp text(photo, %{type: :photo}, _records, team),
    do: Web.MemberPhoto.report_url(team, photo) || ""

  defp text(minutes, %{type: :hours}, _records, _team),
    do: :erlang.float_to_binary(minutes / 60, decimals: 2)

  defp text(value, %{type: :bool}, _records, _team), do: to_string(value)
  defp text(value, %{type: :list}, _records, _team), do: value |> Enum.join("; ") |> safe()

  defp text(value, %{type: :choice, choices: choices}, _records, _team),
    do: choices |> List.wrap() |> Runner.choice_label(value) |> safe()

  defp text(value, %{type: :month}, _records, _team), do: Runner.month_name(value)
  defp text(value, %{type: :day}, _records, _team), do: Date.to_iso8601(value)
  defp text(value, %{type: :weekday}, _records, _team), do: Runner.weekday_name(value)
  defp text(value, %{type: :hour}, _records, _team), do: Runner.hour_text(value)
  defp text(value, _column, _records, _team) when is_binary(value), do: safe(value)
  defp text(value, _column, _records, _team), do: to_string(value)

  defp record_text(nil), do: ""
  defp record_text(%{name: name}), do: name
  defp record_text(%{title: title}), do: title

  defp line(cells), do: Enum.map_join(cells, ",", &field/1) <> "\r\n"

  # Text that starts like a formula gets a quote mark first, so a spreadsheet shows it as
  # text rather than running it.
  defp safe(text) do
    if String.starts_with?(text, ["=", "+", "-", "@"]), do: "'" <> text, else: text
  end

  # A cell with a comma, quote, or line break goes in quotes, its quotes doubled.
  defp field(text) do
    if String.contains?(text, [",", "\"", "\n", "\r"]),
      do: "\"" <> String.replace(text, "\"", "\"\"") <> "\"",
      else: text
  end
end
