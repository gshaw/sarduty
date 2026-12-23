defmodule App.Operation.SaveChecklist do
  @moduledoc """
  Adds, changes, and deletes a team's checklists (#407), for team admins. The form sends
  its lines and readings as text, one a line, which `parse_lines/1` and
  `parse_readings/1` read. A checklist covers a category or a model by the copy's D4H ids,
  or items picked by name. A check keeps the name and lines it was saved with, so a change
  reaches only checks to come. See docs/checklists.md.
  """

  import Ecto.Changeset
  import Ecto.Query

  alias App.Model.Checklist
  alias App.Model.ChecklistItem
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Model.Group
  alias App.Model.Team
  alias App.Repo
  alias Service.NameSort

  # D4H's step text limit, so a later send to D4H's inspections needs no cuts.
  @max_line 100

  @types %{
    name: :string,
    lines: :string,
    readings: :string,
    covers: :string,
    kind_id: :string,
    model_id: :string,
    item_ids: {:array, :string},
    how_often: :string,
    who: :string,
    contents: :boolean
  }

  @doc "The form's fields for `checklist`, as text."
  def form_params(%Checklist{id: nil}) do
    %{
      "covers" => "kind",
      "how_often" => "every_week",
      "who" => "everyone",
      "item_ids" => [],
      "contents" => "false"
    }
  end

  def form_params(%Checklist{} = checklist) do
    team = %Team{id: checklist.team_id}

    %{
      "name" => checklist.name,
      "lines" => lines_text(checklist.lines),
      "readings" => Enum.join(checklist.readings, "\n"),
      "covers" => Atom.to_string(checklist.covers),
      "kind_id" => local_id(EquipmentKind, team, :d4h_kind_id, checklist.d4h_kind_id),
      "model_id" => local_id(EquipmentModel, team, :d4h_model_id, checklist.d4h_model_id),
      "item_ids" => checklist |> Checklist.picked_item_ids() |> Enum.map(&Integer.to_string/1),
      "how_often" => Atom.to_string(checklist.how_often),
      "who" => who_value(checklist),
      "contents" => to_string(checklist.contents)
    }
  end

  defp local_id(_schema, _team, _field, nil), do: nil

  defp local_id(schema, team, field, d4h_id) do
    case Repo.get_by(schema, [{:team_id, team.id}, {field, d4h_id}]) do
      nil -> nil
      row -> Integer.to_string(row.id)
    end
  end

  defp who_value(%Checklist{everyone: true}), do: "everyone"
  defp who_value(%Checklist{group_id: nil}), do: nil
  defp who_value(%Checklist{group_id: id}), do: Integer.to_string(id)

  defp lines_text(lines) do
    Enum.map_join(lines, "\n", fn
      %{"heading" => true, "text" => text} -> "# " <> text
      %{"text" => text} -> text
    end)
  end

  @doc """
  The form's changeset, checked against the team's other checklists' `names` and its
  `choices`: `%{kinds:, models:, items:, groups:}`, the ones it may pick.
  """
  def changeset(params, names, choices) do
    {%{}, @types}
    |> cast(params, Map.keys(@types))
    |> validate_required([:name], message: "Enter a name.")
    |> validate_length(:name,
      max: @max_line,
      message: "Keep the name to #{@max_line} characters."
    )
    |> validate_change(:name, fn :name, name ->
      key = Checklist.line_key(name)

      if Enum.any?(names, &(Checklist.line_key(&1) == key)),
        do: [name: "Another checklist has this name."],
        else: []
    end)
    |> validate_lines()
    |> validate_readings()
    |> validate_inclusion(:covers, ~w(kind model items))
    |> validate_covers(choices)
    |> validate_inclusion(:how_often, Enum.map(Checklist.how_often_options(), &"#{elem(&1, 1)}"))
    |> validate_who(choices.groups)
  end

  defp validate_lines(changeset) do
    text = get_field(changeset, :lines) || ""

    case parse_lines(text, get_field(changeset, :contents) == true) do
      {:ok, _lines} -> changeset
      {:error, message} -> add_error(changeset, :lines, message)
    end
  end

  defp validate_readings(changeset) do
    case parse_readings(get_field(changeset, :readings) || "") do
      {:ok, _readings} -> changeset
      {:error, message} -> add_error(changeset, :readings, message)
    end
  end

  defp validate_covers(changeset, choices) do
    case get_field(changeset, :covers) do
      "kind" -> validate_pick(changeset, :kind_id, choices.kinds, "Select a category.")
      "model" -> validate_pick(changeset, :model_id, choices.models, "Select a model.")
      "items" -> validate_items(changeset, choices.items)
      _other -> changeset
    end
  end

  defp validate_pick(changeset, field, options, message) do
    id = get_field(changeset, field)

    if Enum.any?(options, &(Integer.to_string(&1.id) == id)),
      do: changeset,
      else: add_error(changeset, field, message)
  end

  defp validate_items(changeset, items) do
    if known_item_ids(get_field(changeset, :item_ids), items) == [],
      do: add_error(changeset, :item_ids, "Add an item.", input_id: "checklist_item_pick"),
      else: changeset
  end

  # The picked items it may still cover: one lost or retired since drops off.
  defp known_item_ids(ids, items) do
    known = MapSet.new(items, &Integer.to_string(&1.id))
    ids |> List.wrap() |> Enum.uniq() |> Enum.filter(&MapSet.member?(known, &1))
  end

  defp validate_who(changeset, groups) do
    case get_field(changeset, :who) do
      "everyone" ->
        changeset

      id ->
        if Enum.any?(groups, &(Integer.to_string(&1.id) == id)),
          do: changeset,
          else: add_error(changeset, :who, "Select who it's for.")
    end
  end

  @doc """
  The lines as typed, one a line: a line that starts with # is a heading, without the #
  and the spaces after it. Blank lines go, and spaces at either end. `{:ok, lines}` as
  `%{"text" => _, "heading" => bool}`, or `{:error, message}`. A `contents` checklist
  needs none, since what's inside is its lines.
  """
  def parse_lines(text, contents? \\ false) do
    lines =
      for raw <- String.split(text, ~r/\R/),
          line = String.trim(raw),
          line != "",
          do: heading_or_line(line)

    checked = for %{"heading" => false, "text" => text} <- lines, do: text

    cond do
      checked == [] and not contents? -> {:error, "Add a line to check."}
      Enum.any?(lines, &(String.length(&1["text"]) > @max_line)) -> {:error, too_long()}
      twice = repeated(checked) -> {:error, twice_message(twice)}
      true -> {:ok, lines}
    end
  end

  defp heading_or_line("#" <> rest) do
    case String.trim(rest) do
      "" -> %{"heading" => false, "text" => "#"}
      text -> %{"heading" => true, "text" => text}
    end
  end

  defp heading_or_line(line), do: %{"heading" => false, "text" => line}

  @doc "The readings as typed, one a line. `{:ok, names}` or `{:error, message}`."
  def parse_readings(text) do
    names = for raw <- String.split(text, ~r/\R/), name = String.trim(raw), name != "", do: name

    cond do
      Enum.any?(names, &(String.length(&1) > @max_line)) -> {:error, too_long()}
      twice = repeated(names) -> {:error, twice_message(twice)}
      true -> {:ok, names}
    end
  end

  defp too_long, do: "Keep each line to #{@max_line} characters."

  defp twice_message(text), do: "Each line needs its own words: “#{text}” is there twice."

  defp repeated(texts) do
    found =
      Enum.reduce_while(texts, MapSet.new(), fn text, seen ->
        key = Checklist.line_key(text)

        if MapSet.member?(seen, key),
          do: {:halt, {:twice, text}},
          else: {:cont, MapSet.put(seen, key)}
      end)

    case found do
      {:twice, text} -> text
      _seen -> nil
    end
  end

  @doc "What the form may pick on `team`: its categories, models, items, and groups."
  def choices(%Team{} = team) do
    %{
      kinds: EquipmentKind.get_all(team),
      models: models(team),
      items: items(team),
      groups: Group.get_all(team.id)
    }
  end

  defp models(team) do
    brands =
      App.Model.EquipmentBrand
      |> where([b], b.team_id == ^team.id)
      |> Repo.all()
      |> Map.new(&{&1.d4h_brand_id, &1.title})

    EquipmentModel
    |> where([m], m.team_id == ^team.id)
    |> Repo.all()
    |> Enum.map(&Map.put(&1, :label, model_label(brands[&1.d4h_brand_id], &1.title)))
    |> Enum.sort_by(&{NameSort.key(&1.label), &1.id})
  end

  defp model_label(brand, model), do: EquipmentItem.model_label(%{brand: brand, model: model})

  defp items(team) do
    EquipmentItem
    |> where([i], i.team_id == ^team.id and i.status in ^Checklist.covered_statuses())
    |> Repo.all()
    |> NameSort.by_title()
  end

  @doc "Adds or changes `checklist` from the form's `params`. `{:ok, checklist}` or `{:error, changeset}`."
  def call(%Team{} = team, %Checklist{} = checklist, params, now) do
    choices = choices(team)
    changeset = changeset(params, other_names(team, checklist), choices)

    with {:ok, fields} <- apply_action(changeset, :save) do
      Repo.transaction(fn ->
        saved =
          checklist
          |> change(attributes(team, checklist, fields, choices, now))
          |> Repo.insert_or_update!()

        put_items(saved, known_item_ids(fields[:item_ids], choices.items))
        Repo.preload(saved, :group, force: true)
      end)
    end
  end

  defp other_names(team, checklist) do
    team |> Checklist.get_all() |> Enum.reject(&(&1.id == checklist.id)) |> Enum.map(& &1.name)
  end

  defp attributes(team, checklist, fields, choices, now) do
    contents? = fields[:contents] == true
    {:ok, lines} = parse_lines(fields[:lines] || "", contents?)
    {:ok, readings} = parse_readings(fields[:readings] || "")
    covers = String.to_existing_atom(fields.covers)
    how_often = String.to_existing_atom(fields.how_often)

    %{
      team_id: team.id,
      name: String.trim(fields.name),
      lines: lines,
      readings: readings,
      covers: covers,
      d4h_kind_id: if(covers == :kind, do: d4h_id(choices.kinds, fields[:kind_id], :d4h_kind_id)),
      d4h_model_id:
        if(covers == :model, do: d4h_id(choices.models, fields[:model_id], :d4h_model_id)),
      how_often: how_often,
      how_often_set_at:
        if(checklist.how_often == how_often, do: checklist.how_often_set_at, else: now),
      contents: contents?,
      everyone: fields.who == "everyone",
      group_id: if(fields.who != "everyone", do: String.to_integer(fields.who))
    }
  end

  defp d4h_id(options, id, field) do
    options |> Enum.find(&(Integer.to_string(&1.id) == id)) |> Map.fetch!(field)
  end

  defp put_items(checklist, item_ids) do
    ChecklistItem |> where([ci], ci.checklist_id == ^checklist.id) |> Repo.delete_all()

    if checklist.covers == :items do
      rows =
        for id <- item_ids,
            do: %{
              team_id: checklist.team_id,
              checklist_id: checklist.id,
              equipment_item_id: String.to_integer(id)
            }

      Repo.insert_all(ChecklistItem, rows)
    end
  end

  @doc "Deletes `checklist`. Its checks and problems stay on their items, with its name."
  def delete(%Checklist{} = checklist) do
    Repo.delete!(checklist)
    :ok
  end
end
