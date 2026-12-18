defmodule App.Operation.StartEquipmentBatch do
  @moduledoc """
  A team admin starts an equipment batch (#1224): a name, where it is, and the members who
  may add to it, who see it under For you to do. It adds no item, and nothing in D4H: a
  new place goes with the batch's items.
  """

  alias App.Accounts.User
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchMember
  alias App.Model.EquipmentBatchSetup
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentPlace
  alias App.Model.Team
  alias App.Repo
  alias App.ViewModel.EquipmentBatchStartFormViewModel

  @doc """
  `{:ok, batch}`, `{:error, changeset}` for the form, or `{:error, :gone}` for a team
  without batches or someone who doesn't manage it. `member_ids` that aren't members who
  can log in are left out.
  """
  def call(%Team{} = team, %{user: %User{}} = who, params, member_ids, now) do
    with {:ok, batch} <- Repo.transaction(fn -> start!(team, who, params, member_ids, now) end) do
      Team.to_do_changed(team.id)
      {:ok, batch}
    end
  end

  defp start!(team, who, params, member_ids, now) do
    team = Repo.reload!(team)

    with :ok <- may_start(team, who, now),
         {:ok, form} <- form(team, params),
         {:ok, start} <- start(team, form) do
      insert!(team, who.user, form, start, {member_ids, now})
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp may_start(team, who, now) do
    if EquipmentBatch.on?(team) and EquipmentBatch.admin?(team, who, now) and
         is_nil(who.viewing_as),
       do: :ok,
       else: {:error, :gone}
  end

  def changeset(team, params) do
    EquipmentBatchStartFormViewModel.changeset(
      %EquipmentBatchStartFormViewModel{},
      params,
      EquipmentPlace.get_all(team)
    )
  end

  defp form(team, params),
    do: team |> changeset(params) |> Ecto.Changeset.apply_action(:insert)

  defp start(_team, %{start: "new", new_place: title}), do: {:ok, {:new_place, nil, title}}

  defp start(team, %{start: "place:" <> id} = form) do
    case EquipmentPlace.get_by_d4h_id(team, String.to_integer(id)) do
      nil -> no_start(form)
      place -> {:ok, {:place, place.d4h_location_id, place.title}}
    end
  end

  defp start(team, %{start: "item:" <> id} = form) do
    case Repo.get_by(EquipmentItem, team_id: team.id, d4h_equipment_id: String.to_integer(id)) do
      %{status: status} = item when status in ["operational", "unserviceable"] ->
        {:ok, {:item, item.d4h_equipment_id, item.title}}

      _gone ->
        no_start(form)
    end
  end

  defp no_start(form) do
    {:error,
     form
     |> Ecto.Changeset.change()
     |> Ecto.Changeset.add_error(:start, "Choose where it is.")
     |> Map.put(:action, :insert)}
  end

  defp insert!(team, user, form, {kind, d4h_id, title}, {member_ids, now}) do
    batch =
      Repo.insert!(%EquipmentBatch{
        team_id: team.id,
        user_id: user.id,
        name: form.name,
        start_kind: kind,
        start_d4h_id: d4h_id,
        start_title: title,
        inserted_at: now,
        updated_at: now
      })

    if kind == :new_place, do: insert_place!(batch, title, now)

    for member <- EquipmentBatchMember.candidates(team, now), member.id in member_ids do
      Repo.insert!(%EquipmentBatchMember{
        team_id: team.id,
        equipment_batch_id: batch.id,
        member_id: member.id
      })
    end

    batch
  end

  defp insert_place!(batch, title, now) do
    Repo.insert!(%EquipmentBatchSetup{
      team_id: batch.team_id,
      equipment_batch_id: batch.id,
      kind: :place,
      title: title,
      title_key: EquipmentBatchSetup.title_key(title),
      inserted_at: now,
      updated_at: now
    })
  end
end
