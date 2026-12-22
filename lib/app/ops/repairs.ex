defmodule App.Ops.Repairs do
  @moduledoc """
  How each D4H team uses D4H's equipment repairs, before SAR Duty sends problems there
  (#1258). Counts only, read from D4H: never a repair's title, its words, or a person.
  "within a day" is repairs completed within 24 hours of being added, which is a log of
  work already done rather than a list of what's broken.
  """

  use App.Ops.Task,
    name: "repairs",
    usage: "repairs",
    summary: "How each team uses equipment repairs, in counts, for #1258."

  alias App.Adapter.D4H
  alias App.Model.Team

  @counts [
    "repairs",
    "open",
    "last year",
    "within a day",
    "planned",
    "cause",
    "assigned",
    "due",
    "cost",
    "description",
    "inspection",
    "files"
  ]

  # The repair fields counted when true, in the order of @counts from "planned".
  @parts [
    :planned?,
    :cause?,
    :assigned?,
    :due?,
    :cost?,
    :description?,
    :from_inspection?
  ]

  @day_seconds 86_400

  @impl App.Ops.Task
  def run([]) do
    now = DateTime.utc_now()

    rows =
      Team.get_all_real()
      |> Enum.reject(&D4H.records?/1)
      |> Enum.sort_by(& &1.subdomain)
      |> Enum.map(fn team -> [team.subdomain | row(read(team), now)] end)

    {:ok, %{columns: ["team", "answer" | @counts], rows: rows}}
  end

  def run(_args), do: {:error, "Usage: " <> usage()}

  @doc """
  A team's cells after its name, from `{:ok, repairs, file_count}` or the words for why
  there are none. `file_count` is nil when D4H refuses the documents alone.
  """
  def row({:ok, repairs, file_count}, now) do
    counts = [
      length(repairs),
      Enum.count(repairs, &(not &1.completed?)),
      Enum.count(repairs, &added_last_year?(&1, now)),
      Enum.count(repairs, &within_a_day?/1)
    ]

    parts = Enum.map(@parts, fn part -> Enum.count(repairs, &Map.fetch!(&1, part)) end)

    Enum.concat([["ok"], counts, parts, [file_count || "-"]])
  end

  def row(answer, _now) when is_binary(answer),
    do: [answer | List.duplicate("-", length(@counts))]

  defp added_last_year?(repair, now),
    do: DateTime.after?(repair.created_at, DateTime.add(now, -365, :day))

  defp within_a_day?(%{completed?: true, completed_at: %DateTime{} = completed_at} = repair),
    do: DateTime.diff(completed_at, repair.created_at) < @day_seconds

  defp within_a_day?(_repair), do: false

  defp read(%Team{d4h_access_key: key}) when key in [nil, ""], do: "no key"

  # One team's bad key or slow answer mustn't lose the others' rows.
  defp read(team) do
    context = D4H.build_context_from_team(team)

    case D4H.fetch_repairs(context) do
      {:ok, repairs} -> {:ok, repairs, file_count(D4H.fetch_repair_documents(context))}
      :off -> "off"
    end
  rescue
    error in D4H.Error -> if error.status, do: "failed (#{error.status})", else: "failed"
    _error in Req.TransportError -> "no answer"
  end

  defp file_count({:ok, documents}), do: length(documents)
  defp file_count(:off), do: nil
end
