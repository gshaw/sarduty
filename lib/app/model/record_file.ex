defmodule App.Model.RecordFile do
  use App, :model

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.Member
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Repo

  # A file someone added to a record (#1184): a photo or a document on an activity. `File`
  # is Elixir's own module, hence the name. Everyone on the team sees it unless
  # `admins_only`, Team admins only, is on: `visible/2` is that rule, and every read goes
  # through it, so a member never learns a hidden file is there.
  #
  # The bytes are in the file store, never here (docs/files.md): `key/2` names each
  # variant under `file_token`. A photo is kept as three JPEGs, `original`, `show`, and
  # `tile`; a PDF as it came, `original`, and when SAR Duty could draw it, a picture of
  # its first page, `tile` (`preview`). `name` is what it was picked as, with `.jpeg` for
  # a photo that wasn't a JPEG. `member` is who added it, or nil for a team admin with
  # no member row, and `added_by_user` their login.
  schema "record_files" do
    belongs_to :team, Team
    belongs_to :activity, Activity
    belongs_to :member, Member
    belongs_to :added_by_user, User
    field :name, :string
    field :kind, Ecto.Enum, values: [:photo, :document]
    field :content_type, :string
    field :size, :integer
    field :pages, :integer
    field :width, :integer
    field :height, :integer
    field :preview, :boolean, default: false
    field :file_token, :string, redact: true
    field :admins_only, :boolean, default: false
    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Whether the team has Files (#1184): turned on, and this server has a file store. With
  no store there are no files, no Add files, and no tab.
  """
  def on?(%Team{} = team), do: Team.files?(team) and FileStore.available?()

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
        preview: prepared.kind == :document and Map.has_key?(prepared.files, :tile),
        file_token: FileStore.new_token()
    }
  end

  @doc "The variants a file keeps: a photo's three, or a PDF and, when drawn, its first page."
  def variants(%RecordFile{kind: :photo}), do: [:original, :show, :tile]
  def variants(%RecordFile{preview: true}), do: [:original, :tile]
  def variants(%RecordFile{}), do: [:original]

  @doc "The file store's key for one of the file's variants, under its team's prefix."
  def key(%RecordFile{team_id: team_id, file_token: token} = file, variant)
      when is_binary(token),
      do: FileStore.key(:teams, team_id, :record_file, token, file_name(file, variant))

  @doc "Each of the file's keys, as `{variant, key}`."
  def keys(%RecordFile{} = file), do: for(v <- variants(file), do: {v, key(file, v)})

  defp file_name(%RecordFile{kind: :photo}, variant), do: "#{variant}.jpg"
  defp file_name(%RecordFile{}, :tile), do: "tile.png"
  defp file_name(%RecordFile{}, :original), do: "original.pdf"

  @doc "The content type of one of the file's variants."
  def content_type(%RecordFile{kind: :document}, :tile), do: "image/png"
  def content_type(%RecordFile{content_type: type}, _variant), do: type

  @doc """
  The files `viewer` sees. `viewer` is `%{team_admin?: boolean}`: a team admin sees
  every file, and anyone else only those every member sees. A team admin viewing as a
  member is a member here.
  """
  def visible(query, %{team_admin?: true}), do: query
  def visible(query, _viewer), do: where(query, [f], not f.admins_only)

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
  def for_activity(%Activity{id: activity_id, team_id: team_id}, viewer) do
    RecordFile
    |> where([f], f.team_id == ^team_id and f.activity_id == ^activity_id)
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

  @sorts ~w(added- added name name- size- size by by-)

  @doc """
  The sorts a list of files takes, as the address names them: `added-`, newest first,
  then `added`, `name`, `name-`, `size-`, `size`, `by`, and `by-`.
  """
  def sorts, do: @sorts

  @doc """
  Pure. The files in `sort`'s order. `added_by` names who added each, for `by`. A name
  sorts ignoring case, and a tie keeps the newest first.
  """
  def sort(files, sort, added_by \\ fn _file -> "" end) do
    newest = Enum.sort_by(files, &{&1.inserted_at, &1.id}, &newer?/2)

    case sort_by(sort, added_by) do
      nil -> newest
      :oldest -> Enum.reverse(newest)
      {key, order} -> Enum.sort_by(newest, key, order)
    end
  end

  defp sort_by("added", _added_by), do: :oldest
  defp sort_by("name", _added_by), do: {&String.downcase(&1.name), :asc}
  defp sort_by("name-", _added_by), do: {&String.downcase(&1.name), :desc}
  defp sort_by("size-", _added_by), do: {& &1.size, :desc}
  defp sort_by("size", _added_by), do: {& &1.size, :asc}
  defp sort_by("by", added_by), do: {&String.downcase(added_by.(&1) || ""), :asc}
  defp sort_by("by-", added_by), do: {&String.downcase(added_by.(&1) || ""), :desc}
  defp sort_by(_newest, _added_by), do: nil

  defp newer?({at, id}, {other_at, other_id}) do
    case DateTime.compare(at, other_at) do
      :gt -> true
      :lt -> false
      :eq -> id >= other_id
    end
  end

  @doc "Sets Team admins only on the file, for App.Operation.SetFileAccess."
  def access_changeset(%RecordFile{} = file, admins_only) when is_boolean(admins_only),
    do: change(file, admins_only: admins_only)
end
