defmodule App.Report.TeamIsolationTest do
  # Typed and AI-written report text becomes SQL, and one missing team_id in the catalog
  # would show another team's rows (#1182, T4). A row carries no team_id, only the values
  # and sums it projects, so the test is a before and after: every built-in report and a
  # fixed set of fuzzed ones, run for Coast Range SAR, give the same rows, totals, and
  # menus once a second team with its own members, activities, and hours is added.
  use App.DataCase, async: true

  alias App.CoastRange
  alias App.Model.EquipmentItem
  alias App.Operation.SeedCoastRange
  alias App.Report
  alias App.Report.BuiltIn
  alias App.Report.Catalog
  alias App.Report.Context
  alias App.ReportWords
  alias App.SilverBasin

  @now ~U[2026-06-15 19:00:00Z]
  @fuzzed 150
  @words [:title, :name, :code, :checklist_name, :text, :line_text]

  # A menu of each list of titles the catalog reads, which no built-in report shows.
  @menus [
    "select title from equipment where kind = :kind\nfilter kind 'Kind' required\n  each kind",
    "select name from members where groups includes (:group)\n" <>
      "filter group 'Group' required\n  each groups"
  ]

  test "a second team changes nothing in the first team's reports" do
    team = SeedCoastRange.call(Repo, @now)[{:team, :coastrange}]
    analyze()
    texts = Enum.map(BuiltIn.all(), & &1.query) ++ @menus ++ every_subject(team) ++ fuzzed()
    before = Enum.map(texts, &run(team, &1))
    choices = choices(team)

    assert Enum.count(before, &match?({{:ok, %{rows: [_ | _]}}, _page}, &1)) >=
             length(BuiltIn.all())

    add_second_team()
    analyze()

    for {was, now} <- Enum.zip(choices, choices(team)), was != now do
      {subject, field, _choices} = was
      flunk("Another team's rows changed the choices of #{subject}.#{field}")
    end

    for {text, was, now} <- Enum.zip([texts, before, Enum.map(texts, &run(team, &1))]),
        was != now do
      # The results too: a report stopped at the runner's time limit differs as well.
      flunk("""
      Another team's rows changed this report:
      #{text}
      before: #{inspect(was, limit: 50)}
      after: #{inspect(now, limit: 50)}
      """)
    end
  end

  # Every test rolls back, so Postgres can think these tables are empty, and then picks a
  # plan that runs past the report's 2 seconds.
  defp analyze, do: Repo.query!("ANALYZE activities, attendances, members")

  # Coast Range SAR again under another name, so every subject has rows on both teams,
  # and Silver Basin SAR. The twin's titles, names, and checks' words are its own, so a
  # menu of another team's shows, and so are its card codes, which are unique across teams.
  defp add_second_team do
    [{:team, key, team, []} | rows] = CoastRange.build(@now)
    twin = %{team | name: "Coast Range Twin", subdomain: "coasttwin", d4h_team_id: 990_001}
    SeedCoastRange.insert(Repo, [{:team, key, twin, []} | Enum.map(rows, &twin/1)])
    SeedCoastRange.insert(Repo, SilverBasin.build(@now))
  end

  defp twin({kind, key, row, links}) do
    row =
      Enum.reduce(@words, row, fn field, row ->
        case Map.get(row, field) do
          "" <> text -> Map.put(row, field, "Twin " <> text)
          _other -> row
        end
      end)

    {kind, key, twin_kind(row), links}
  end

  defp twin_kind(%EquipmentItem{kind: "" <> kind} = item), do: %{item | kind: "Twin " <> kind}
  defp twin_kind(row), do: row

  defp run(team, text) do
    context = Context.new(team, @now)
    {Report.run(text, team, %{}, @now), Report.page_in(context, text)}
  end

  defp every_subject(team) do
    context = Context.new(team, @now)

    for subject <- Catalog.subjects(),
        [field | _rest] = Catalog.shown_fields(subject, context),
        do: "select #{field.name} from #{subject.name}"
  end

  defp choices(team) do
    context = Context.new(team, @now)

    for subject <- Catalog.subjects(),
        %{choices: choices} = field <- Catalog.shown_fields(subject, context),
        is_function(choices, 1),
        do: {subject.name, field.name, choices.(context)}
  end

  # The same bytes every run, so a failure names a query that fails again.
  defp fuzzed do
    :rand.seed(:exsss, {11, 82, 2026})

    for _n <- 1..@fuzzed do
      changes = :rand.uniform(6)
      (1 + 4 * changes) |> random_bytes() |> ReportWords.query()
    end
  end

  defp random_bytes(n), do: for(_i <- 1..n, into: <<>>, do: <<:rand.uniform(256) - 1>>)
end
