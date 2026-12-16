defmodule App.Operation.SendBatchStep do
  @moduledoc """
  One write of an equipment batch (#1224): a place, a group, a category, an item, or a
  photo, as its own change set of one row, source `:batches`. The step is saved as
  `:sending` with its row before the call, so a write is never lost track of, and D4H's
  answer as it comes: added; refused, when D4H said no (4xx) or was never asked; or
  unknown, when it didn't say, since it may have it.
  """

  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchPhoto
  alias App.Operation.ApplyChangeSet
  alias App.Operation.RunEquipmentBatch
  alias App.Repo

  @doc """
  Writes `row` for `step`, one of the batch's setups, items, or photos, and returns the
  step as saved. `opts` are ApplyChangeSet's.
  """
  def call(team, user, step, %ChangeSetRow{} = row, opts \\ []) do
    {:ok, {step, set}} = Repo.transaction(fn -> ask!(team, user, step, row) end)
    tell(step)
    result = ApplyChangeSet.call(team, set, user, DateTime.utc_now(), opts)
    step = RunEquipmentBatch.record!(step, answer(team, result))
    tell(step)
    step
  end

  defp ask!(team, user, step, row) do
    set =
      ChangeSet.propose!(
        %ChangeSet{team_id: team.id, source: :batches, proposed_by_user_id: user.id},
        [row]
      )

    [%{id: row_id}] = set.rows
    changes = [outcome: :sending, failure: nil, change_set_row_id: row_id]
    {step |> Ecto.Changeset.change(changes) |> Repo.update!(), set}
  end

  defp tell(step),
    do:
      EquipmentBatch.changed(%EquipmentBatch{id: step.equipment_batch_id, team_id: step.team_id})

  defp answer(_team, {:ok, [%{status: :applied, d4h_record_id: id} = row]}) when is_integer(id),
    do: {:added, id, row.new_value["d4h_document_id"]}

  defp answer(_team, {:ok, [%{error: text, answer: nil, status: status}]})
       when status in [:failed, :skipped],
       do: {:refused, text}

  defp answer(team, {:ok, [%{answer: %D4H.Error{status: status} = error}]})
       when status in 400..499,
       do: {:refused, D4H.error_text(team, error)}

  defp answer(team, {:ok, [_unanswered]}),
    do: {:unknown, "#{D4H.service_name(team)} did not answer."}

  defp answer(_team, {:error, :no_team_key}),
    do: {:refused, "Save your team's access key in team settings first."}

  defp answer(team, {:error, error}), do: {:refused, D4H.error_text(team, error)}

  @doc """
  Sends one photo to item `d4h_equipment_id`. `title` is what D4H files it under, kept
  with the photo before it goes, and `profile?` makes it the item's picture.
  """
  def send_photo(team, user, %EquipmentBatchPhoto{} = photo, d4h_equipment_id, title, profile?) do
    photo = photo |> Ecto.Changeset.change(title: title) |> Repo.update!()

    row = %ChangeSetRow{
      action: :attach_equipment_photo,
      d4h_record_id: d4h_equipment_id,
      old_value: %{},
      new_value: %{
        "d4h_equipment_id" => d4h_equipment_id,
        "title" => title,
        "profile" => profile?
      }
    }

    call(team, user, photo, row, photo: bytes(photo))
  end

  defp bytes(photo) do
    case photo |> EquipmentBatchPhoto.key(:original) |> FileStore.get() do
      {:ok, bytes} -> bytes
      _missing -> nil
    end
  end

  @doc """
  A draft's photos as they're sent: `{photo, title, profile?}`, the first its picture. A
  photo keeps the name it first went with.
  """
  def photos(draft) do
    draft.photos
    |> Enum.reject(&(&1.state == :refused))
    |> Enum.with_index(1)
    |> Enum.map(fn {photo, number} ->
      {photo, photo.title || "#{draft.title} · Photo #{number}", number == 1}
    end)
  end
end
