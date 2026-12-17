defmodule App.Model.RecordFile do
  use App, :model

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.Member
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Repo

  # A file someone added to a record (#1184): a photo or a document on an activity, an
  # equipment item, or an equipment model, exactly one of them. A model's file shows on
  # every item of the model. `File` is Elixir's own module, hence the name. Everyone on the team sees it unless
  # `admins_only`, Team admins only, is on: `visible/2` is that rule, and every read goes
  # through it, so a member never learns a hidden file is there.
  #
  # The bytes are in the file store, never here (docs/files.md): `key/2` names each
  # variant under `file_token`. A photo is kept as three JPEGs, `original`, `show`, and
  # `tile`; a PDF as it came, `original`, and when SAR Duty could draw it, a picture of
  # its first page, `tile` (`preview`). `name` is what it was picked as, with `.jpeg` for
  # a photo that wasn't a JPEG, until someone renames it (App.Operation.RenameFile). Any
  # other type is kept as it came, `original`, and is only ever downloaded. `member` is
  # who added it, or nil for a team admin with no member row, and `added_by_user` their
  # login. `d4h_document_id` is the D4H document a file was copied from, whose Added is
  # when D4H got it.
  #
  # `checking` is on until the store's virus check finds every variant clean
  # (App.Operation.CheckFile, Part 2). Until then nobody sees the file but whoever added
  # it, and only by its name on the Files tab (`checking_on/3`).
  schema "record_files" do
    belongs_to :team, Team
    belongs_to :activity, Activity
    belongs_to :equipment_item, EquipmentItem
    belongs_to :equipment_model, EquipmentModel
    belongs_to :member, Member
    belongs_to :added_by_user, User
    field :name, :string
    field :kind, Ecto.Enum, values: [:photo, :document, :other]
    field :content_type, :string
    field :size, :integer
    field :pages, :integer
    field :width, :integer
    field :height, :integer
    field :preview, :boolean, default: false
    field :file_token, :string, redact: true
    field :admins_only, :boolean, default: false
    field :d4h_document_id, :integer
    field :checking, :boolean, default: false
    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Whether the team has Files (#1184): turned on, and this server has a file store. With
  no store there are no files, no Add files, and no tab.
  """
  def on?(%Team{} = team), do: Team.files?(team) and FileStore.available?()

  @doc """
  Tells the team's open pages that the file was added, cleared by the virus check,
  changed, or deleted, on the team's topic (Team.topic/1): an activity's file as a change
  to the activity (Activity.changed/2), and an item's or a model's as
  `{:item_files_changed, item_id, model_id}`, one of them nil. Never the process that made
  the change.
  """
  def changed(%RecordFile{activity_id: id, team_id: team_id}) when is_integer(id),
    do: Activity.changed(team_id, id)

  def changed(%RecordFile{team_id: team_id} = file) do
    Phoenix.PubSub.broadcast_from(
      App.PubSub,
      self(),
      Team.topic(team_id),
      {:item_files_changed, file.equipment_item_id, file.equipment_model_id}
    )
  end

  @doc """
  The row with what Service.RecordFile.prepare/2 made of a file, and a new token for its
  keys. A PDF has a preview when its first page was drawn.
  """
  def prepared(%RecordFile{} = file, prepared) do
    %{
      file
      | name: prepared.name,
        kind: prepared.kind,
        content_type: prepared.content_type,
        size: prepared.size,
        pages: prepared.pages,
        width: prepared.width,
        height: prepared.height,
        preview: Map.has_key?(prepared.files, :tile) and prepared.kind != :photo,
        file_token: FileStore.new_token(),
        checking: FileStore.checks_viruses?()
    }
  end

  @doc "Whether the file is a PDF, which shows in the page and has a first page to draw."
  def pdf?(%RecordFile{content_type: type}), do: type == "application/pdf"

  @doc "The variants a file keeps: a photo's three, or a PDF and, when drawn, its first page."
  def variants(%RecordFile{kind: :photo}), do: [:original, :show, :tile]
  def variants(%RecordFile{preview: true}), do: [:original, :tile]
  def variants(%RecordFile{}), do: [:original]

  def key(%RecordFile{team_id: team_id, file_token: token} = file, variant)
      when is_binary(token),
      do: FileStore.key(:teams, team_id, :record_file, token, file_name(file, variant))

  def keys(%RecordFile{} = file), do: for(v <- variants(file), do: {v, key(file, v)})

  @doc """
  Puts the file's variants in the file store, from `bytes`, a map of variant to bytes,
  before its row is inserted. `:ok`, or the first error.
  """
  def put_variants(%RecordFile{} = file, bytes) do
    file
    |> keys()
    |> Enum.reduce_while(:ok, fn {variant, key}, :ok ->
      case FileStore.put(key, Map.fetch!(bytes, variant), content_type(file, variant)) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  @doc "Queues the file's stored variants to go, for a row that was never inserted."
  def delete_variants_later(%RecordFile{} = file),
    do: file |> keys() |> Enum.map(&elem(&1, 1)) |> FileStore.delete_later()

  defp file_name(%RecordFile{kind: :photo}, variant), do: "#{variant}.jpg"
  defp file_name(%RecordFile{}, :tile), do: "tile.png"

  defp file_name(%RecordFile{} = file, :original),
    do: if(pdf?(file), do: "original.pdf", else: "original.bin")

  def content_type(%RecordFile{kind: kind}, :tile) when kind != :photo, do: "image/png"
  def content_type(%RecordFile{content_type: type}, _variant), do: type

  @doc """
  The files `viewer` sees. `viewer` is `%{team_admin?: boolean}`: a team admin sees
  every file, and anyone else only those every member sees. A team admin viewing as a
  member is a member here. Nobody sees a file still being checked: whoever added it
  gets only its name on the Files tab, through checking_on/3.
  """
  def visible(query, %{team_admin?: true}), do: where(query, [f], not f.checking)
  def visible(query, _viewer), do: where(query, [f], not f.checking and not f.admins_only)

  @doc """
  The files on the record that `user` added and the virus check hasn't passed yet,
  newest first (#1184 R33): an activity's, a model's, or with the item's `model`, an
  item's and its model's. A copy from D4H is nobody's until it's clean.
  """
  def checking_on(record, model \\ nil, user)

  def checking_on(_record, _model, nil), do: []

  def checking_on(record, model, %User{id: user_id}) do
    record
    |> record_query(model)
    |> where([f], f.checking and f.added_by_user_id == ^user_id and is_nil(f.d4h_document_id))
    |> order_by([f], desc: f.inserted_at, desc: f.id)
    |> preload([:member, :added_by_user, :equipment_model])
    |> Repo.all()
  end

  defp record_query(%Activity{id: activity_id, team_id: team_id}, _model),
    do: where(RecordFile, [f], f.team_id == ^team_id and f.activity_id == ^activity_id)

  defp record_query(%EquipmentItem{} = item, model), do: item_query(item, model)

  defp record_query(%EquipmentModel{id: model_id, team_id: team_id}, _model),
    do: where(RecordFile, [f], f.team_id == ^team_id and f.equipment_model_id == ^model_id)

  @doc """
  Pure. Whether the file is `who`'s own: the member who added it, or for a team admin
  with no member row, their login. `who` is `%{member:, user:}`.
  """
  def own?(%RecordFile{member_id: nil, added_by_user_id: user_id}, %{user: %User{id: id}}),
    do: user_id == id

  def own?(%RecordFile{member_id: nil}, _who), do: false
  def own?(%RecordFile{member_id: member_id}, %{member: %Member{id: id}}), do: member_id == id
  def own?(%RecordFile{}, _who), do: false

  @doc """
  The activity's files `viewer` sees, newest first, each with who added it. Pages sort
  them again as they show them (`sort/2`).
  """
  def for_activity(%Activity{} = activity, viewer) do
    activity
    |> record_query(nil)
    |> visible(viewer)
    |> order_by([f], desc: f.inserted_at, desc: f.id)
    |> preload([:member, :added_by_user])
    |> Repo.all()
  end

  @doc """
  One of the activity's files `viewer` sees, with who added it. A member never gets one
  on an activity D4H has deleted, as they never get its page. Raises when there is
  none, so the page or the route is not found.
  """
  def find_visible!(%Team{id: team_id}, activity_id, id, %{team_admin?: team_admin?} = viewer) do
    RecordFile
    |> where([f], f.team_id == ^team_id and f.activity_id == ^activity_id and f.id == ^id)
    |> join(:inner, [f], a in assoc(f, :activity), as: :activity)
    |> where([activity: a], a.team_id == ^team_id)
    |> where([activity: a], ^team_admin? or is_nil(a.deleted_at))
    |> visible(viewer)
    |> preload([:member, :added_by_user])
    |> Repo.one!()
  end

  @doc """
  The item's files `viewer` sees, newest first: its own and its model's, each with who
  added it and its model. `model` is the item's EquipmentModel, or nil.
  """
  def for_item(%EquipmentItem{} = item, model, viewer) do
    item
    |> item_query(model)
    |> visible(viewer)
    |> order_by([f], desc: f.inserted_at, desc: f.id)
    |> preload([:member, :added_by_user, :equipment_model])
    |> Repo.all()
  end

  @doc """
  One of the item's files `viewer` sees, its own or its model's, with who added it and
  its model. Raises when there is none, so the page or the route is not found.
  """
  def find_visible_on_item!(%EquipmentItem{} = item, model, id, viewer) do
    item
    |> item_query(model)
    |> where([f], f.id == ^id)
    |> visible(viewer)
    |> preload([:member, :added_by_user, :equipment_model])
    |> Repo.one!()
  end

  defp item_query(%EquipmentItem{id: item_id, team_id: team_id}, model) do
    query = where(RecordFile, [f], f.team_id == ^team_id)

    case model do
      %EquipmentModel{id: model_id, team_id: ^team_id} ->
        where(query, [f], f.equipment_item_id == ^item_id or f.equipment_model_id == ^model_id)

      _none ->
        where(query, [f], f.equipment_item_id == ^item_id)
    end
  end

  @doc "The model's own files `viewer` sees, newest first, as for_item/3 gives an item's."
  def for_model(%EquipmentModel{} = model, viewer) do
    model
    |> record_query(nil)
    |> visible(viewer)
    |> order_by([f], desc: f.inserted_at, desc: f.id)
    |> preload([:member, :added_by_user, :equipment_model])
    |> Repo.all()
  end

  @doc """
  One of the model's files `viewer` sees, with who added it and the model. Raises when
  there is none, so the page or the route is not found.
  """
  def find_visible_on_model!(%EquipmentModel{} = model, id, viewer) do
    model
    |> record_query(nil)
    |> where([f], f.id == ^id)
    |> visible(viewer)
    |> preload([:member, :added_by_user, :equipment_model])
    |> Repo.one!()
  end

  @doc """
  The item's photo for the top of its page (#1184 R42): of its own photos every member
  sees, the one added first, else its model's, picked the same way, else nil.
  """
  def item_photo(%EquipmentItem{} = item, model) do
    own = first_photo(where(RecordFile, [f], f.equipment_item_id == ^item.id), item.team_id)
    own || (model && model_photo(model))
  end

  @doc "The model's photo for the top of its page, picked as item_photo/2 picks an item's."
  def model_photo(%EquipmentModel{} = model),
    do: first_photo(where(RecordFile, [f], f.equipment_model_id == ^model.id), model.team_id)

  defp first_photo(query, team_id) do
    query
    |> where([f], f.team_id == ^team_id and f.kind == :photo)
    |> where([f], not f.admins_only and not f.checking)
    |> order_by([f], asc: f.inserted_at, asc: f.id)
    |> limit(1)
    |> Repo.one()
  end

  @doc "How many files are on the item itself, or on the model, for a delete's confirm."
  def count_on(%EquipmentItem{id: id, team_id: team_id}),
    do:
      RecordFile
      |> where([f], f.team_id == ^team_id and f.equipment_item_id == ^id)
      |> count_rows()

  def count_on(%EquipmentModel{id: id, team_id: team_id}),
    do:
      RecordFile
      |> where([f], f.team_id == ^team_id and f.equipment_model_id == ^id)
      |> count_rows()

  defp count_rows(query), do: Repo.aggregate(query, :count)

  @doc """
  Deletes the files `query` finds, their rows and their stored variants queued to go
  (FileStore.delete_later/1), when their record goes (#1184 R46). Run it in the
  transaction that removes the record, before the record, so no row is left to cascade.
  """
  def delete_all(query) do
    files = Repo.all(query)
    files |> Enum.flat_map(&keys/1) |> Enum.map(&elem(&1, 1)) |> FileStore.delete_later()
    ids = Enum.map(files, & &1.id)
    RecordFile |> where([f], f.id in ^ids) |> Repo.delete_all()
    length(files)
  end

  @doc "The files on the team's items in `item_ids`, for delete_all/1."
  def on_items(team_id, item_ids),
    do: where(RecordFile, [f], f.team_id == ^team_id and f.equipment_item_id in ^item_ids)

  @doc "The files on the team's models in `model_ids`, for delete_all/1."
  def on_models(team_id, model_ids),
    do: where(RecordFile, [f], f.team_id == ^team_id and f.equipment_model_id in ^model_ids)

  @doc "A model merged into another gives it its files (#1184 R46)."
  def move_to_model(team_id, from_model_id, to_model_id) do
    team_id
    |> on_models([from_model_id])
    |> Repo.update_all(set: [equipment_model_id: to_model_id])
  end

  @sorts ~w(added- added name name- size- size by by-)
  @item_sorts @sorts ++ ~w(for for-)

  @doc """
  The sorts a list of files takes, as the address names them: `added-`, newest first,
  then `added`, `name`, `name-`, `size-`, `size`, `by`, and `by-`.
  """
  def sorts, do: @sorts

  @doc "An item's sorts: sorts/0's, and `for` and `for-`, by its For column (#1184 R39)."
  def item_sorts, do: @item_sorts

  @doc """
  Pure. The files in `sort`'s order. `labels` names who added each, `by`, and on an item
  who each is for, `for`, as functions of the file. A name sorts ignoring case, and a
  tie keeps the newest first.
  """
  def sort(files, sort, labels \\ %{}) do
    newest = Enum.sort_by(files, &{&1.inserted_at, &1.id}, &newer?/2)

    case sort_by(sort, labels) do
      nil -> newest
      :oldest -> Enum.reverse(newest)
      {key, order} -> Enum.sort_by(newest, key, order)
    end
  end

  defp sort_by("added", _labels), do: :oldest
  defp sort_by("name", _labels), do: {&String.downcase(&1.name), :asc}
  defp sort_by("name-", _labels), do: {&String.downcase(&1.name), :desc}
  defp sort_by("size-", _labels), do: {& &1.size, :desc}
  defp sort_by("size", _labels), do: {& &1.size, :asc}
  defp sort_by("by", labels), do: {label(labels, :by), :asc}
  defp sort_by("by-", labels), do: {label(labels, :by), :desc}
  defp sort_by("for", labels), do: {label(labels, :for), :asc}
  defp sort_by("for-", labels), do: {label(labels, :for), :desc}
  defp sort_by(_newest, _labels), do: nil

  defp label(labels, name) do
    label = Map.get(labels, name, fn _file -> "" end)
    &String.downcase(label.(&1) || "")
  end

  defp newer?({at, id}, {other_at, other_id}) do
    case DateTime.compare(at, other_at) do
      :gt -> true
      :lt -> false
      :eq -> id >= other_id
    end
  end

  def access_changeset(%RecordFile{} = file, admins_only) when is_boolean(admins_only),
    do: change(file, admins_only: admins_only)

  def name_changeset(%RecordFile{} = file, name) when is_binary(name),
    do: change(file, name: name)
end
