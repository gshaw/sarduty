defmodule App.Operation.SaveSafetyReportFields do
  @moduledoc """
  A team admin sets who answers each of the team's safety report fields on team
  settings' Safety reports tab (#841 step 3). Only SAR Duty keeps it: D4H has no such
  setting. Every field is checked first, and none changes unless all may
  (App.Model.SafetyReportField.check/2).
  """

  alias App.Model.CustomField
  alias App.Model.SafetyReportField
  alias App.Model.Team
  alias App.Repo

  @doc """
  `params` are the form's Filled in by values by the field's local id. `{:ok, fields}`,
  or `{:error, errors}` with each refused one's text by its local id.
  """
  def call(%Team{} = team, params) when is_map(params) do
    fields = SafetyReportField.get_all(team.id)
    checked = Enum.map(fields, &{&1, check(&1, params[Integer.to_string(&1.id)])})

    case for({field, {:error, text}} <- checked, into: %{}, do: {field.id, text}) do
      errors when errors == %{} -> {:ok, save(checked)}
      errors -> {:error, errors}
    end
  end

  # A field the form didn't send keeps what it has.
  defp check(field, nil), do: {:ok, SafetyReportField.filled_by(field)}
  defp check(field, value), do: SafetyReportField.check(field, value)

  defp save(checked) do
    {:ok, fields} =
      Repo.transaction(fn ->
        for {%CustomField{} = field, {:ok, filled_by}} <- checked do
          field |> Ecto.Changeset.change(filled_by: filled_by) |> Repo.update!()
        end
      end)

    fields
  end
end
