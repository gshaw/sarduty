defmodule App.Operation.SaveEquipmentBatchCategories do
  @moduledoc """
  A team admin matches an equipment batch's drafts to categories (#1224), and names the
  ones D4H doesn't have. A new category, and the group D4H files it under, belong to the
  batch until it's sent: nothing here writes to D4H, and an organization's lists never
  change.
  """

  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchSetup
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.SaveEquipmentBatchItem
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewModel.EquipmentBatchCategoryFormViewModel

  @doc """
  Saves the rows the page showed: `choices` is `%{draft_id => {version, value}}`, `value`
  a category as the item form has it. `:batch_changed`, with nothing saved, when someone
  changed or deleted one of them since. A draft added since keeps what it has.
  """
  def call(team, who, batch_id, choices, now),
    do: ChangeEquipmentBatch.run(team, who, batch_id, :admin, now, &save_reviewed(&1, choices))

  defp save_reviewed(tree, choices) do
    rows =
      for {id, {version, value}} <- choices,
          do: {EquipmentBatchTree.draft(tree, id), version, value}

    if Enum.all?(rows, fn {draft, version, _value} -> draft && draft.version == version end),
      do: save(tree, rows),
      else: {:error, :batch_changed}
  end

  defp save(tree, rows) do
    changed =
      for {draft, _version, value} <- rows,
          EquipmentBatchItem.open?(draft),
          fields = SaveEquipmentBatchItem.category_fields(tree, value),
          fields != Map.take(draft, [:category_id, :d4h_kind_id]) do
        draft
        |> Ecto.Changeset.change(fields)
        |> Ecto.Changeset.change(version: draft.version + 1, outcome: :unsent, failure: nil)
        |> Repo.update!()
      end

    {:ok, length(changed)}
  end

  @doc """
  Adds a category to the batch's own list, with its group when that's new. `groups` are
  D4H's, read by the page. `{:ok, setup}` or `{:error, changeset}`.
  """
  def add(team, who, batch_id, params, groups, now) do
    ChangeEquipmentBatch.run(team, who, batch_id, :admin, now, fn tree ->
      with {:ok, form} <-
             tree |> changeset(params, groups) |> Ecto.Changeset.apply_action(:insert),
           {:ok, group} <- group(tree, form, groups, now) do
        {:ok, insert!(tree, :category, form.title, now, [item_type: form.item_type] ++ group)}
      end
    end)
  end

  @doc "The new category form's changeset."
  def changeset(tree, params, groups) do
    setups = Enum.group_by(tree.setups, & &1.kind, & &1.title)

    EquipmentBatchCategoryFormViewModel.changeset(
      %EquipmentBatchCategoryFormViewModel{},
      params,
      %{
        categories: Enum.map(tree.kinds, & &1.title) ++ Map.get(setups, :category, []),
        groups: Enum.map(groups, & &1.title) ++ Map.get(setups, :group, [])
      }
    )
  end

  defp group(tree, %{group: "add", new_group: title}, _groups, now),
    do: {:ok, [group_id: insert!(tree, :group, title, now, []).id]}

  defp group(tree, %{group: "new:" <> id} = form, _groups, _now) do
    case Enum.find(tree.setups, &(&1.kind == :group and "#{&1.id}" == id)) do
      nil -> no_group(form)
      group -> {:ok, [group_id: group.id]}
    end
  end

  defp group(_tree, %{group: "d4h:" <> id} = form, groups, _now) do
    case groups |> own_groups() |> Enum.find(&("#{&1.d4h_group_id}" == id)) do
      nil -> no_group(form)
      group -> {:ok, [group_d4h_id: group.d4h_group_id, group_title: group.title]}
    end
  end

  @doc "D4H's groups a new category can go in: the team's own, never its organization's."
  def own_groups(groups), do: Enum.reject(groups, & &1.organization_owned)

  defp no_group(form) do
    {:error,
     form
     |> Ecto.Changeset.change()
     |> Ecto.Changeset.add_error(:group, "Choose a group.")
     |> Map.put(:action, :insert)}
  end

  defp insert!(tree, kind, title, now, fields) do
    %EquipmentBatchSetup{
      team_id: tree.team.id,
      equipment_batch_id: tree.batch.id,
      kind: kind,
      title: title,
      title_key: EquipmentBatchSetup.title_key(title),
      inserted_at: now,
      updated_at: now
    }
    |> struct!(fields)
    |> Repo.insert!()
  end
end
