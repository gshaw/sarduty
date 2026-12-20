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
  alias App.ViewModel.EquipmentBatchItemFormViewModel

  @doc """
  Saves the rows the page showed: `choices` is `%{draft_id => {version, params}}`, where
  `params` is the item form's `"category"` and, for a supply counted here, `"quantity"`.
  `{:ok, count}` changed; `:batch_changed`, with nothing saved, when someone changed or
  deleted one of them since; or `{:error, {:invalid, %{draft_id => text}}}` for
  quantities that can't be saved. A draft added since keeps what it has.
  """
  def call(team, who, batch_id, choices, now),
    do: ChangeEquipmentBatch.run(team, who, batch_id, :admin, now, &save_reviewed(&1, choices))

  defp save_reviewed(tree, choices) do
    rows =
      for {id, {version, params}} <- choices,
          do: {EquipmentBatchTree.draft(tree, id), version, params}

    if Enum.all?(rows, fn {draft, version, _params} -> draft && draft.version == version end),
      do: save(tree, rows),
      else: {:error, :batch_changed}
  end

  defp save(tree, rows) do
    rows =
      for {draft, _version, params} <- rows,
          EquipmentBatchItem.open?(draft),
          do: {draft, changes(tree, draft, params)}

    case for({draft, {:error, text}} <- rows, into: %{}, do: {draft.id, text}) do
      errors when errors == %{} -> {:ok, rows |> Enum.map(&update!/1) |> Enum.sum()}
      errors -> {:error, {:invalid, errors}}
    end
  end

  defp changes(tree, draft, params) do
    fields = SaveEquipmentBatchItem.category_fields(tree, params["category"])

    case quantity(tree, draft, params) do
      {:ok, quantity} -> {:ok, Map.put(fields, :quantity, quantity)}
      error -> error
    end
  end

  # A category on its own never touches the count: the review says when they don't fit.
  defp quantity(tree, draft, %{"quantity" => _entered} = params) do
    form = EquipmentBatchItemFormViewModel.from_draft(draft)

    case SaveEquipmentBatchItem.changeset(tree, draft, form, params) do
      %{valid?: true} = changeset -> {:ok, Ecto.Changeset.get_field(changeset, :quantity)}
      %{errors: [{_field, {text, _opts}} | _rest]} -> {:error, text}
    end
  end

  defp quantity(_tree, draft, _params), do: {:ok, draft.quantity}

  defp update!({draft, {:ok, fields}}) do
    if fields == Map.take(draft, Map.keys(fields)) do
      0
    else
      draft
      |> Ecto.Changeset.change(fields)
      |> Ecto.Changeset.change(version: draft.version + 1, outcome: :unsent, failure: nil)
      |> Repo.update!()

      1
    end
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
