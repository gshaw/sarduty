defmodule Web.RowCountTest do
  use ExUnit.Case, async: true

  # A table of 6 rows or more gets a count line over it (/styles/table#count, #1190):
  # `<.row_count count={length(rows)} …>` between it and the table before it, counting
  # its own rows. Any other table is listed here with why, such as the list a page's
  # filter bar, tiles, or pages already count.

  @page_counts "the tiles, filter bar, or pages over it count it"

  @uncounted %{
    {"lib/web/components/activity_table.ex", "@id"} => "drawn only under tiles or a filter bar",
    {"lib/web/components/attendance_filter_table.ex", ~s("attendance_collection")} =>
      @page_counts,
    {"lib/web/components/files.ex", "@id"} => "the Files tab counts it over the grid or list",
    {"lib/web/components/report_table.ex", "@id"} => "drawn only under tiles or a filter bar",
    {"lib/web/live/activity_members_live.ex", ~s("members-table")} => @page_counts,
    {"lib/web/live/admin/event_collection_live.ex", ~s("events")} => @page_counts,
    {"lib/web/live/admin_dashboard_live.ex", ~s("teams")} => @page_counts,
    {"lib/web/live/certificate_collection_live.ex", ~s("\#{@view}-certificates")} => @page_counts,
    {"lib/web/live/chore_collection_live.ex", "@id"} => @page_counts,
    {"lib/web/live/group_collection_live.ex", ~s("group_collection")} => @page_counts,
    {"lib/web/live/member_collection_live.ex", ~s("member_collection")} => @page_counts,
    {"lib/web/live/milestone_collection_live.ex", ~s("milestones")} => @page_counts,
    {"lib/web/live/org/team_collection_live.ex", ~s("teams")} => @page_counts,
    {"lib/web/live/qualification_collection_live.ex", ~s("qualification_collection")} =>
      @page_counts,
    {"lib/web/live/qualification_collection_live.ex", ~s("expiring_qualifications")} =>
      @page_counts,
    {"lib/web/live/qualification_live.ex", ~s("\#{@view}_awards")} => @page_counts,
    {"lib/web/live/report_collection_live.ex", ~s("reports")} => @page_counts,
    {"lib/web/live/safety_report_collection_live.ex", ~s("\#{@view}-safety-reports")} =>
      @page_counts,
    {"lib/web/live/safety_report_collection_live.ex", ~s("yours-safety-reports")} =>
      "a member's own safety reports, a short list (Gerry, 2026-12-09)",
    {"lib/web/live/tax_credit_letter_collection_live.ex", ~s("member_collection")} =>
      @page_counts,
    {"lib/web/live/whiteboard_live.ex", ~s("whiteboard-notes")} => @page_counts,
    {"lib/web/components/table.ex", ~s("users")} => "the table component's own example",
    {"lib/web/components/published_pdf.ex", ~s("\#{@id}-table")} =>
      "a letter's or form's versions, read for the newest, not counted",
    {"lib/web/components/travel_tab.ex", ~s("travel-not-set")} =>
      "the warning over it counts who has travel to set",
    {"lib/web/live/activity_attendance_live.ex", ~s("no-show-list")} =>
      "a step in sending attendance, which the Send button counts",
    {"lib/web/live/activity_attendance_live.ex", ~s("changes")} =>
      "the Send button counts the changes: Send 12 changes",
    {"lib/web/live/activity_attendance_live.ex", ~s("times")} =>
      "the sentence over it counts the members",
    {"lib/web/live/activity_equipment_live.ex", ~s("item-search-results")} =>
      "search results, which change as you type",
    {"lib/web/live/activity_members_live/ask.ex", ~s("ask-to")} =>
      "a step in the Members tab, whose Send button counts the emails",
    {"lib/web/live/activity_members_live/update.ex", ~s("update-to-members")} =>
      "a step in the Members tab, whose Send button counts the emails",
    {"lib/web/live/activity_members_live/update.ex", ~s("update-to-\#{status}")} =>
      "a step in the Members tab, whose Send button counts the emails",
    {"lib/web/live/activity_members_live/remove_before_start.ex", "@id"} =>
      "a step in the Members tab, whose Remove button counts the members",
    {"lib/web/live/activity_take_attendance_live.ex", ~s("scans")} =>
      "Take attendance counts with Here now",
    {"lib/web/live/activity_template_live.ex", "@id"} =>
      "Enough at and Full at, one row; and the fields to fill, which get no line",
    {"lib/web/live/admin/team_live.ex", ~s("team-delete-table")} =>
      "what deleting a team takes, one row a kind of record",
    {"lib/web/live/member_standing_live.ex", ~s("no-show-list")} =>
      "the sentence over it counts the year's no-shows",
    {"lib/web/live/me_activities_live.ex", ~s("attendance")} =>
      "the Activities tile over it is the count",
    {"lib/web/live/report_history_live.ex", ~s("report-versions")} =>
      "a report's saves, read for the newest, not counted",
    {"lib/web/live/settings/access_key_live.ex", ~s("key-refused-rows")} =>
      "what the access key cannot do, a few of D4H's permissions",
    {"lib/web/live/settings/notifications_live.ex", ~s("notifications")} =>
      "the team's notification settings, a fixed list",
    {"lib/web/live/template_form_live.ex", ~s("group-results")} =>
      "search results, which change as you type",
    {"lib/web/live/template_form_live.ex", ~s("tag-search-results")} =>
      "search results, which change as you type"
  }

  defp files do
    "lib/web/**/*.{ex,heex}"
    |> Path.wildcard()
    |> Enum.reject(&String.starts_with?(&1, "lib/web/controllers/style_guide_html/"))
  end

  # The text from `from` up to `stop`, passing over any `stop` inside braces: a tag up to
  # its `>`, or an expression up to its closing `}`.
  defp until(text, from, stop) do
    text
    |> binary_part(from, byte_size(text) - from)
    |> String.graphemes()
    |> Enum.reduce_while({0, []}, &step(&1, &2, stop))
    |> elem(1)
    |> Enum.reverse()
    |> Enum.join()
  end

  defp step(stop, {0, acc}, stop), do: {:halt, {0, acc}}
  defp step(char, {depth, acc}, _stop), do: {:cont, {depth + nesting(char), [char | acc]}}

  defp nesting("{"), do: 1
  defp nesting("}"), do: -1
  defp nesting(_char), do: 0

  defp braced(text, at), do: until(text, at + 1, "}")
  defp tag_text(source, at), do: until(source, at, ">")

  defp attr(text, name) do
    case Regex.run(~r/\s#{name}=([{"])/, text, return: :index) do
      [_, {at, _}] ->
        if binary_part(text, at, 1) == "{",
          do: braced(text, at),
          else: hd(Regex.run(~r/"[^"]*"/, binary_part(text, at, byte_size(text) - at)))

      nil ->
        nil
    end
  end

  defp tags(source, tag) do
    for [{at, _}] <- Regex.scan(~r/<\.#{tag}\b/, source, return: :index) do
      text = tag_text(source, at)

      %{
        at: at,
        rows: attr(text, "rows"),
        count: attr(text, "count"),
        id: attr(text, "id")
      }
    end
  end

  # A grouped table (`groups=`) keeps the counts in its title rows. A `<.table>` with
  # neither rows nor groups is one a doc names.
  defp tables(source), do: source |> tags("table") |> Enum.filter(& &1.rows)

  defp uncounted do
    for path <- files(),
        source = File.read!(path),
        counts = tags(source, "row_count"),
        tables = tables(source),
        {table, from} <- Enum.zip(tables, [0 | Enum.map(tables, & &1.at)]),
        not Enum.any?(counts, &over?(&1, table, from)),
        do: {path, table.id}
  end

  defp over?(count, table, from),
    do: count.at in from..table.at and counts?(count.count, table.rows)

  # `length(@top_ips)` counts `Enum.with_index(@top_ips, 1)` too.
  defp counts?(count, rows) do
    case Regex.run(~r/^length\((.+)\)$/, count) do
      [_, counted] -> count =~ rows or rows =~ counted
      nil -> count =~ rows
    end
  end

  test "the parser finds the tables and their counts" do
    tables = for path <- files(), table <- tables(File.read!(path)), do: table
    assert length(tables) >= 90

    counts = for path <- files(), count <- tags(File.read!(path), "row_count"), do: count
    assert length(counts) >= 40
  end

  test "a table has a count line over it, or a reason here" do
    unlisted = uncounted() |> Enum.uniq() |> Enum.reject(&Map.has_key?(@uncounted, &1))

    assert unlisted == [],
           "Add <.row_count count={length(rows)} noun=\"…\" /> over the table (/styles/table#count), or its reason to @uncounted:\n" <>
             Enum.map_join(unlisted, "\n", &inspect/1)
  end

  test "every table without a count is still in the code" do
    stale = Map.keys(@uncounted) -- Enum.uniq(uncounted())
    assert stale == [], "Counted now or gone, so remove from @uncounted: #{inspect(stale)}"
  end
end
