defmodule App.Operation.ReserveLabels do
  @moduledoc """
  Print labels (#1224): a team admin reserves the next sheet of free codes, a prefix and
  a number, and downloads them as labels (App.Operation.DrawLabels). A free code is one
  the team hasn't reserved and none of its items has as a barcode, lost and retired
  ones too, ignoring case and spaces at the ends (`EquipmentLabel.taken_keys/1`); a run
  skips every other. A reserved code stays the team's until an item has it, printed or
  not. The database holds each code once a team, and the transaction holds the team's
  labels from its start (`EquipmentLabel.hold!/1`), so two prints never get the same
  code.
  """

  alias App.Accounts.User
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentLabel
  alias App.Model.EquipmentLabelRun
  alias App.Model.Team
  alias App.Repo
  alias App.ViewModel.EquipmentLabelsFormViewModel

  # One Letter sheet of Avery 5160: 3 across, 10 down.
  @per_sheet 30
  @first_number "101"

  def per_sheet, do: @per_sheet

  @doc "`{:ok, run}` with its labels, or `{:error, changeset}` for the form."
  def call(%Team{} = team, %User{} = user, params, now) do
    with {:ok, form} <-
           EquipmentLabelsFormViewModel.validate(%EquipmentLabelsFormViewModel{}, params) do
      Repo.transaction(fn -> reserve(team, user, form, now) end)
    end
  end

  defp reserve(team, user, form, now) do
    EquipmentLabel.hold!(team.id)
    codes = codes(form.prefix, form.first_number, @per_sheet, EquipmentLabel.taken_keys(team.id))

    run =
      Repo.insert!(%EquipmentLabelRun{
        team_id: team.id,
        user_id: user.id,
        prefix: form.prefix,
        first_number: form.first_number,
        inserted_at: now,
        updated_at: now
      })

    labels =
      Enum.map(codes, fn code ->
        %{
          team_id: team.id,
          equipment_label_run_id: run.id,
          code: code,
          code_key: EquipmentItem.code_key(code)
        }
      end)

    Repo.insert_all(EquipmentLabel, labels)
    Repo.preload(run, :labels)
  end

  @doc """
  Pure. The first `count` codes from `prefix` and `first_number` whose keys aren't in
  `taken`, in order. The number keeps the width typed, so "0101" goes on to "0102", and
  past "9999" to "10000".
  """
  def codes(prefix, first_number, count, taken) do
    width = String.length(first_number)

    first_number
    |> String.to_integer()
    |> Stream.iterate(&(&1 + 1))
    |> Stream.map(&(prefix <> (&1 |> Integer.to_string() |> String.pad_leading(width, "0"))))
    |> Stream.reject(&MapSet.member?(taken, EquipmentItem.code_key(&1)))
    |> Enum.take(count)
  end

  @doc """
  Pure. The form Print labels opens with: the prefix and first number of the team's
  `last` run, or none, with the number moved on to the first free one; with no run, the
  team's initials and the first free number from 101.
  """
  def suggest(%Team{} = team, last, taken) do
    {prefix, from} =
      case last do
        %EquipmentLabelRun{prefix: prefix, first_number: number} -> {prefix, number}
        nil -> {initials(team), @first_number}
      end

    %EquipmentLabelsFormViewModel{prefix: prefix, first_number: first_free(prefix, from, taken)}
  end

  @doc "Pure. The first free number for `prefix` from `from`, 101 unless given, keeping its width."
  def first_free(prefix, from \\ @first_number, taken) do
    [code] = codes(prefix, from, 1, taken)
    String.replace_prefix(code, prefix, "")
  end

  # The first letters of the team name's first 2 words, and a hyphen: "CR-" for Coast
  # Range SAR. A name of one word gives its first 2 letters.
  defp initials(%Team{name: name, subdomain: subdomain}) do
    letters =
      case Regex.scan(~r/\b[A-Za-z]/, name || "") do
        [[a], [b] | _rest] ->
          a <> b

        _fewer ->
          ~r/[A-Za-z]/ |> Regex.scan((name || "") <> subdomain) |> Enum.take(2) |> Enum.join()
      end

    String.upcase(letters) <> "-"
  end
end
