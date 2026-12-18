defmodule App.Operation.SaveEquipmentBatchItem do
  @moduledoc """
  Adds a draft to an equipment batch, or changes one (#1224), as the crew's phones save
  them. A barcode is claimed for the draft in the same transaction that saves it
  (`EquipmentItem.claim_code/3`, backed by a unique index), holding the team's codes
  (`EquipmentLabel.hold!/1`), so 2 phones never give one code to 2 items, even in two
  batches. Nothing here writes to D4H.
  """

  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentLabel
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewModel.EquipmentBatchItemFormViewModel

  @doc """
  Adds an item in `place`. `{:ok, draft}`; `{:error, changeset}` for the form; or
  `{:error, reason}` for `ChangeEquipmentBatch.error_text/1`.

  In `opts`: `like:`, the id of the draft this one repeats, which puts both in one run.
  """
  def add(team, who, batch_id, place, params, now, opts \\ []),
    do:
      add_stored(
        team,
        who,
        batch_id,
        &add_to(&1, place, params, [], {who, opts[:like], now}),
        now
      )

  @doc """
  The same, with `photos:` in `opts`, as `SaveEquipmentBatchPhoto.prepare/2` made them, the
  item's picture first. Nothing is added when a photo didn't store.
  """
  def add_with_photos(team, who, batch_id, place, params, now, opts) do
    added = {who, opts[:like], now}

    SaveEquipmentBatchPhoto.with_stored(team, Keyword.get(opts, :photos, []), fn tokens ->
      add_stored(team, who, batch_id, &add_to(&1, place, params, tokens, added), now)
    end)
  end

  defp add_stored(team, who, batch_id, add, now),
    do: ChangeEquipmentBatch.run(team, who, batch_id, :crew, now, add)

  defp add_to(tree, place, params, tokens, added) do
    EquipmentLabel.hold!(tree.team.id)

    with {:ok, values} <- values(tree, nil, %EquipmentBatchItemFormViewModel{}, params),
         :ok <- EquipmentBatchTree.takes(tree, place) do
      ChangeEquipmentBatch.unpack(tree, place)
      {:ok, insert!(tree, place, values, tokens, added)}
    end
  end

  defp insert!(tree, place, values, tokens, {who, like, now}) do
    draft =
      %EquipmentBatchItem{
        team_id: tree.team.id,
        equipment_batch_id: tree.batch.id,
        user_id: who.user.id,
        run: run(tree, like),
        inserted_at: now,
        updated_at: now
      }
      |> struct!(EquipmentBatchItem.place_fields(place))
      |> Ecto.Changeset.change(fields(values))
      |> Repo.insert!()

    for {token, position} <- Enum.with_index(tokens, 1),
        do: SaveEquipmentBatchPhoto.insert!(draft, token, position, who, now)

    draft
  end

  defp run(_tree, nil), do: Ecto.UUID.generate()

  defp run(tree, like) do
    case EquipmentBatchTree.draft(tree, like) do
      nil -> Ecto.UUID.generate()
      draft -> draft.run
    end
  end

  @doc """
  Changes draft `draft_id`, which the form opened as `form` at `version`. `:changed` when
  someone changed it since, with nothing saved.
  """
  def change(team, who, batch_id, draft_id, version, form, params, now) do
    ChangeEquipmentBatch.run(team, who, batch_id, :crew, now, fn tree ->
      EquipmentLabel.hold!(team.id)

      with {:ok, draft} <- ChangeEquipmentBatch.find_open(tree, draft_id),
           :ok <- same_version(draft, version),
           {:ok, values} <- values(tree, draft, form, params) do
        {:ok,
         draft
         |> Ecto.Changeset.change(fields(values))
         |> Ecto.Changeset.change(version: version + 1, outcome: :unsent, failure: nil)
         |> Repo.update!()}
      end
    end)
  end

  defp same_version(%{version: version}, version), do: :ok
  defp same_version(_draft, _version), do: {:error, :changed}

  @doc """
  The form's changeset, as the page checks it while someone types and as it saves: the
  form's own checks, that the category is one the batch can use, and that nothing else
  has the barcode.
  """
  def changeset(tree, draft, form, params) do
    category =
      EquipmentBatchTree.category(
        tree,
        category_fields(tree, params["category"] || form.category)
      )

    changeset =
      EquipmentBatchItemFormViewModel.changeset(form, params, category && category.item_type)

    changeset
    |> check_category(tree)
    |> check_code(tree, draft)
    |> check_inside(tree, draft)
  end

  defp values(tree, draft, form, params) do
    with {:ok, form} <-
           tree |> changeset(draft, form, params) |> Ecto.Changeset.apply_action(:insert),
         do: {:ok, form |> Map.from_struct() |> Map.merge(category_fields(tree, form.category))}
  end

  defp check_category(changeset, tree) do
    value = Ecto.Changeset.get_field(changeset, :category)
    fields = category_fields(tree, value)

    if value in [nil, ""] or EquipmentBatchTree.category(tree, fields) != nil,
      do: changeset,
      else: Ecto.Changeset.add_error(changeset, :category, "Choose a category.")
  end

  defp check_code(changeset, tree, draft) do
    case EquipmentItem.claim_code(
           tree.team.id,
           Ecto.Changeset.get_field(changeset, :barcode),
           draft
         ) do
      :ok ->
        changeset

      {:taken, holder} ->
        Ecto.Changeset.add_error(changeset, :barcode, EquipmentItem.code_taken_text(holder))
    end
  end

  defp check_inside(changeset, _tree, nil), do: changeset

  defp check_inside(changeset, tree, draft) do
    quantity = Ecto.Changeset.get_field(changeset, :quantity)

    if is_integer(quantity) and quantity > 1 and EquipmentBatchTree.inside(tree, draft.id) != [],
      do:
        Ecto.Changeset.add_error(
          changeset,
          :quantity,
          "This item has others inside. Move them, or enter 1."
        ),
      else: changeset
  end

  @doc "A form's category as a draft's 2 fields, `:d4h_kind_id` and `:category_id`."
  def category_fields(tree, "new:" <> id) do
    setup = Enum.find(tree.setups, &(&1.kind == :category and "#{&1.id}" == id))
    %{category_id: setup && setup.id, d4h_kind_id: nil}
  end

  def category_fields(tree, "kind:" <> id) do
    kind = Enum.find(tree.kinds, &("#{&1.d4h_kind_id}" == id))
    %{category_id: nil, d4h_kind_id: kind && kind.d4h_kind_id}
  end

  def category_fields(_tree, _later), do: %{category_id: nil, d4h_kind_id: nil}

  defp fields(values) do
    values
    |> Map.take([
      :title,
      :category_id,
      :d4h_kind_id,
      :barcode,
      :serial,
      :quantity,
      :brand,
      :model,
      :expires_on,
      :notes
    ])
    |> Map.put(:code_key, code_key(values.barcode))
  end

  defp code_key(barcode) do
    case EquipmentItem.claim_key(barcode) do
      "" -> nil
      key -> key
    end
  end
end
