defmodule Web.Components.Files do
  @moduledoc """
  What the pages that show a record's files share (#1184): where a file is, who added
  it, its small picture, the grid, the list, Add files, a file uploading, and Overview's
  photos. A
  file only team admins see is blurred wherever a small picture of it shows, with a lock
  on it, so it can't be read off a shared screen; its page shows it sharp. A file still
  being checked for viruses shows only to whoever added it, by its name with a spinning
  "Checking", and opens nothing. The Files tab itself is Web.Components.FilesTab. See
  /styles/grid-or-list.
  """

  use Phoenix.Component

  use Phoenix.VerifiedRoutes,
    endpoint: Web.Endpoint,
    router: Web.Router,
    statics: Web.static_paths()

  import Web.Components.A
  import Web.Components.Columns, only: [date_cell: 1, date_fit: 1]

  import Web.Components.Core,
    only: [icon: 1, badge: 1, busy_photo: 1, button: 1, input: 1, spinner: 1]

  import Web.Components.PageActions
  import Web.Components.PersonHead, only: [person_head: 1]
  import Web.Components.Table

  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.Member
  alias App.Model.RecordFile
  alias App.Model.Team
  alias Phoenix.LiveView.JS
  alias Service.Format

  @typedoc """
  Where a file shows, which its addresses hang under: an activity, an item, whose page
  also shows its model's files, or a model.
  """
  @type on :: {:activity, integer()} | {:item, integer()} | {:model, integer()}

  @doc "Where a record's files show."
  def on(%Activity{id: id}), do: {:activity, id}
  def on(%EquipmentItem{id: id}), do: {:item, id}
  def on(%EquipmentModel{id: id}), do: {:model, id}

  @doc "The record's Files tab, with `query`'s choices."
  def tab_path(team, on, query \\ [])

  def tab_path(team, {:activity, id}, query),
    do: ~p"/teams/#{team}/activities/#{id}/files?#{query}"

  def tab_path(team, {:item, id}, query), do: ~p"/teams/#{team}/equipment/#{id}/files?#{query}"

  def tab_path(team, {:model, id}, query),
    do: ~p"/teams/#{team}/equipment/models/#{id}/files?#{query}"

  @doc "The file's own page, under the record it's shown on."
  def page_path(%Team{} = team, {:activity, id}, %RecordFile{id: file_id}),
    do: ~p"/teams/#{team}/activities/#{id}/files/#{file_id}"

  def page_path(%Team{} = team, {:item, id}, %RecordFile{id: file_id}),
    do: ~p"/teams/#{team}/equipment/#{id}/files/#{file_id}"

  def page_path(%Team{} = team, {:model, id}, %RecordFile{id: file_id}),
    do: ~p"/teams/#{team}/equipment/models/#{id}/files/#{file_id}"

  @doc """
  One of the file's variants, for an `<img>`, a frame, or a link: `:tile`, `:show`, or
  `:original`. `download: true` sends the original as an attachment.
  """
  def file_path(%Team{} = team, on, %RecordFile{} = file, variant, opts \\ [])
      when variant in [:tile, :show, :original] do
    query = [size: variant] ++ if(opts[:download], do: [download: 1], else: [])
    raw_file_path(team, on, file, query)
  end

  defp raw_file_path(team, {:activity, id}, file, query),
    do: ~p"/teams/#{team}/activities/#{id}/files/#{file.id}/file?#{query}"

  defp raw_file_path(team, {:item, id}, file, query),
    do: ~p"/teams/#{team}/equipment/#{id}/files/#{file.id}/file?#{query}"

  defp raw_file_path(team, {:model, id}, file, query),
    do: ~p"/teams/#{team}/equipment/models/#{id}/files/#{file.id}/file?#{query}"

  @doc """
  Who added each file, as people read it, by the file's id: the member's name, or for a
  team admin with no member row, who their login is on the team (Member.name_for_user/3),
  or for a copy from D4H with no member, the service's name (#1184 R51). Nil when
  neither is left. Needs `member` and `added_by_user` loaded.
  """
  def added_by(files, %Team{} = team, now) do
    logins = logins(files, team, now)

    Map.new(files, fn
      %RecordFile{member: %Member{name: name}} = file ->
        {file.id, name}

      %RecordFile{added_by_user_id: nil, d4h_document_id: id} = file when is_integer(id) ->
        {file.id, D4H.service_name(team)}

      file ->
        {file.id, logins[file.added_by_user_id]}
    end)
  end

  # Who each login is on the team, once each, for the files a team admin with no member
  # row added.
  defp logins(files, team, now) do
    users = for %RecordFile{member: nil, added_by_user: user} <- files, uniq: true, do: user
    Map.new(users, &{&1 && &1.id, Member.name_for_user(team, &1, now)})
  end

  @doc """
  On an item, who each file is for, by the file's id (#1184 R39): the item's name for
  its own, and "Every F-550" for its model's. Needs `equipment_model` loaded.
  """
  def for_labels(files, %EquipmentItem{title: title}) do
    Map.new(files, fn
      %RecordFile{equipment_model: %{title: model}} = file -> {file.id, "Every #{model}"}
      file -> {file.id, title}
    end)
  end

  @doc ~s(The file's size, and a PDF's pages when SAR Duty counted them: "96 KB · 2 pages".)
  def size_text(%RecordFile{size: size, pages: pages}) when is_integer(pages),
    do: "#{Format.file_size(size)} · #{Format.count(pages, one: "%d page", many: "%d pages")}"

  def size_text(%RecordFile{size: size}), do: Format.file_size(size)

  @doc """
  Whether the file has a picture to show: a photo, or a PDF SAR Duty could draw, once
  the virus check passes it.
  """
  def picture?(%RecordFile{checking: true}), do: false
  def picture?(%RecordFile{kind: :photo}), do: true
  def picture?(%RecordFile{preview: preview}), do: preview

  @doc ~s(A plain tile's type: "PDF", or the name's ending in capitals, "XLSX", or "FILE".)
  def type_text(%RecordFile{} = file) do
    if RecordFile.pdf?(file) do
      "PDF"
    else
      case file.name |> Path.extname() |> String.trim_leading(".") do
        "" -> "FILE"
        ending -> String.upcase(ending)
      end
    end
  end

  attr :id, :string, required: true
  attr :file, RecordFile, required: true
  attr :team, Team, required: true
  attr :on, :any, required: true, doc: "on/1's, where the file shows"
  attr :class, :string, default: nil
  attr :src, :string, default: nil, doc: "the image in place of the file's, for /styles"
  attr :spin, :boolean, default: false, doc: "spins until the picture has loaded"

  @doc """
  The file's small picture: a photo's tile, a PDF's first page, or a plain tile with its
  type, "PDF" for one SAR Duty couldn't draw and "XLSX" for a spreadsheet. Blurred with a
  lock when only team admins see it.
  """
  def picture(assigns) do
    ~H"""
    <span
      id={@id}
      class={[
        "file-picture",
        @spin && picture?(@file) && "is-loading",
        @file.admins_only && "is-locked",
        !picture?(@file) && "is-plain",
        @class
      ]}
      phx-hook={@spin && picture?(@file) && "PictureLoad"}
    >
      <img
        :if={picture?(@file)}
        src={@src || file_path(@team, @on, @file, :tile)}
        alt=""
        width={@file.width}
        height={@file.height}
        loading="lazy"
        decoding="async"
      />
      <.spinner :if={@spin && picture?(@file)} class="busy-photo-status file-picture-busy" />
      <span :if={!picture?(@file)} class="file-picture-type">
        <.icon name="file" />{type_text(@file)}
      </span>
      <span :if={@file.admins_only} class="file-picture-lock">
        <.icon name="lock" size={:sm} /><span class="sr-only">Team admins only</span>
      </span>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :files, :list, required: true
  attr :team, Team, required: true
  attr :on, :any, required: true, doc: "on/1's, where the files show"
  attr :src, :any, default: nil, doc: "a function from a file to its image, for /styles"
  slot :uploading, doc: "upload_tile/1 for each file uploading, first in the grid"

  @doc """
  The grid: a photo at its own shape and any other file as its first page, each with
  its name under it, cut short when long. Each opens the file's page, but for one still
  being checked.
  """
  def file_grid(assigns) do
    ~H"""
    <ul id={@id} class="file-grid">
      {render_slot(@uploading)}
      <li
        :for={file <- @files}
        id={"#{@id}-#{file.id}"}
        class={["file-grid-item", file.kind == :photo && !file.checking && "is-photo"]}
      >
        <div :if={file.checking} class="file-grid-checking">
          <.busy_photo id={"#{@id}-#{file.id}-checking"} size={:thumb}>Checking</.busy_photo>
          <span class="file-grid-name" title={file.name}>{file.name}</span>
        </div>
        <.link :if={!file.checking} navigate={page_path(@team, @on, file)} aria-label={file.name}>
          <.picture
            id={"#{@id}-#{file.id}-picture"}
            file={file}
            team={@team}
            on={@on}
            src={@src && @src.(file)}
            spin
          />
          <span class="file-grid-name" title={file.name}>{file.name}</span>
        </.link>
      </li>
    </ul>
    """
  end

  attr :id, :string, required: true

  defp checking(assigns) do
    ~H"""
    <.badge id={@id}>
      <.spinner>Checking</.spinner>
    </.badge>
    """
  end

  attr :id, :string, required: true, doc: "the start of every id in it"
  attr :upload, Phoenix.LiveView.UploadConfig, required: true, doc: "the file picker's"
  attr :team_admin?, :boolean, default: false, doc: "shows Only team admins see the files I add"
  attr :admins_only?, :boolean, default: false, doc: "whether that check box is ticked"

  attr :on, :atom,
    default: :activity,
    values: [:activity, :item, :model],
    doc:
      "an activity's hint asks to leave out anyone the team came to help, and a model's says where its files show"

  slot :inner_block, doc: "anything else the files need first, beside the check box"

  @doc """
  Add files, at the top of a list of files (/styles/file-drop#list): the green button opens
  the file picker, what the files need first sits beside it, and the rules go under it.
  """
  def add_files(assigns) do
    ~H"""
    <.page_actions id={"#{@id}-actions"}>
      <:add>
        <.button
          id={"#{@id}-add"}
          type="button"
          variant={:success}
          phx-click={JS.dispatch("click", to: "##{@upload.ref}")}
        >
          Add files
        </.button>
        <span :if={@team_admin?} class="files-admins-only">
          <.input
            type="checkbox"
            id={"#{@id}-admins-only"}
            name="admins_only"
            checked={@admins_only?}
          />
          <label for={"#{@id}-admins-only"}>Only team admins see the files I add</label>
        </span>
        {render_slot(@inner_block)}
      </:add>
      <:note>
        <span id={"#{@id}-hint"}>
          <span class="drop-words">Or drop them anywhere on this page.</span>
          Up to {Service.RecordFile.max_files()} at a time, {Format.file_size(
            Service.RecordFile.max_bytes()
          )} each.
          <span :if={@on == :activity}>
            Nothing that shows or names someone the team came to help{if @team_admin?,
              do: ", unless only team admins see it"}.
          </span>
          <span :if={@on == :model}>They show on every item of this model.</span>
        </span>
      </:note>
    </.page_actions>
    """
  end

  attr :id, :string, required: true
  attr :entry, Phoenix.LiveView.UploadEntry, required: true
  attr :adding, :boolean, default: false, doc: "uploaded, and being added"
  attr :target, :any, default: nil, doc: "the component that sends `cancel`"

  @doc """
  A file uploading, as a tile for file_grid/1's `uploading`: a photo faded with how far
  it has got, any other file plain, then its name and Cancel. Once it's up it says
  Adding… and can't be cancelled. Cancel sends `cancel` with the entry's `ref`.
  """
  def upload_tile(assigns) do
    assigns =
      assign(assigns, photo?: String.starts_with?(assigns.entry.client_type || "", "image/"))

    ~H"""
    <li id={@id} class={["file-grid-item is-uploading", @photo? && "is-photo"]}>
      <.busy_photo entry={@photo? && @entry} size={:thumb}>
        {if @adding, do: "Adding…", else: Format.percent(@entry.progress)}
      </.busy_photo>
      <span class="file-grid-name" title={@entry.client_name}>{@entry.client_name}</span>
      <.a
        :if={!@adding}
        id={"#{@id}-cancel"}
        href="#"
        phx-click="cancel"
        phx-value-ref={@entry.ref}
        phx-target={@target}
        aria-label={"Cancel #{@entry.client_name}"}
      >Cancel</.a>
    </li>
    """
  end

  attr :id, :string, required: true
  attr :files, :list, required: true
  attr :team, Team, required: true
  attr :on, :any, required: true, doc: "on/1's, where the files show"
  attr :added_by, :map, required: true, doc: "added_by/3's names"
  attr :for, :map, default: nil, doc: "on an item, who each file is for, by its id: for/2's"
  attr :sort, :string, required: true
  attr :path_fn, :any, required: true, doc: "the tab's address with the sort changed"
  attr :src, :any, default: nil, doc: "a function from a file to its image, for /styles"

  attr :checkable, :any,
    default: nil,
    doc:
      "the ids of the files the viewer may check, to delete together, or nil for no check boxes"

  attr :checked, :any, default: MapSet.new(), doc: "the ids checked"

  @doc """
  The list: a row for each file, its small picture and name, on an item who it's for,
  its size, who added it, and when. Every header sorts it.
  """
  def file_list(assigns) do
    assigns =
      assign(assigns,
        sizes: ["999 KB", "99.9 MB"],
        names: assigns.added_by |> Map.values() |> Enum.reject(&is_nil/1) |> Enum.uniq(),
        for_widths: if(assigns.for, do: assigns.for |> Map.values() |> Enum.uniq(), else: [])
      )

    ~H"""
    <.table id={@id} rows={@files} row_id={&"#{@id}-#{&1.id}"} sort={@sort} path_fn={@path_fn}>
      <:col :let={file} :if={@checkable} label="" class="w-px" select_all>
        <input
          :if={MapSet.member?(@checkable, file.id)}
          type="checkbox"
          id={"#{@id}-#{file.id}-check"}
          name="file_ids[]"
          value={file.id}
          checked={MapSet.member?(@checked, file.id)}
          aria-label={"Check #{file.name}"}
        />
      </:col>
      <:col :let={file} label="File" sorts={[{"↑", "name"}, {"↓", "name-"}]}>
        <span :if={file.checking} class="file-list-file">
          <.picture
            id={"#{@id}-#{file.id}-picture"}
            file={file}
            team={@team}
            on={@on}
            class="is-small"
          />
          <span>
            <span id={"#{@id}-#{file.id}-name"}>{file.name}</span>
            <.checking id={"#{@id}-#{file.id}-checking"} />
          </span>
        </span>
        <span :if={!file.checking} class="file-list-file">
          <.link navigate={page_path(@team, @on, file)} tabindex="-1" aria-hidden="true">
            <.picture
              id={"#{@id}-#{file.id}-picture"}
              file={file}
              team={@team}
              on={@on}
              class="is-small"
              src={@src && @src.(file)}
            />
          </.link>
          <span>
            <.a id={"#{@id}-#{file.id}-name"} navigate={page_path(@team, @on, file)}>{file.name}</.a>
            <.badge :if={file.admins_only}>Team admins only</.badge>
          </span>
        </span>
      </:col>
      <:col :let={file} :if={@for} label="For" sorts={[{"↑", "for"}, {"↓", "for-"}]} fit={@for_widths}>
        {@for[file.id]}
      </:col>
      <:col
        :let={file}
        label="Size"
        align="right"
        sorts={[{"↓", "size-"}, {"↑", "size"}]}
        fit={@sizes}
      >
        {Format.file_size(file.size)}
      </:col>
      <:col :let={file} label="Added by" sorts={[{"↑", "by"}, {"↓", "by-"}]} fit={@names}>
        {@added_by[file.id]}
      </:col>
      <:col
        :let={file}
        label="Added"
        sorts={[{"↓", "added-"}, {"↑", "added"}]}
        fit={date_fit(@team.timezone)}
      >
        <.date_cell value={file.inserted_at} timezone={@team.timezone} />
      </:col>
    </.table>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :photo, :any, required: true, doc: "a RecordFile, or nil or false for none"
  attr :team, Team, required: true
  attr :on, :any, required: true, doc: "on/1's, where the photo shows"

  @doc """
  The title of an item's or a model's page, its photo (RecordFile.item_photo/2 and
  model_photo/1) leading it as a team's logo does, and opening the photo's page. With no
  photo, only the title.
  """
  def record_head(assigns) do
    ~H"""
    <.person_head :if={@photo} id={"#{@id}-head"} class="team-head mb-6" name={@title}>
      <:picture>
        <.link
          id={"#{@id}-photo"}
          class="record-head-photo"
          navigate={page_path(@team, @on, @photo)}
          aria-label={@photo.name}
        >
          <img
            class="team-head-logo"
            src={file_path(@team, @on, @photo, :tile)}
            alt=""
            width={@photo.width}
            height={@photo.height}
          />
        </.link>
      </:picture>
    </.person_head>
    <h1 :if={!@photo} class="title">{@title}</h1>
    """
  end

  attr :id, :string, required: true
  attr :files, :list, required: true, doc: "every file the viewer sees, newest first"
  attr :checking, :integer, default: 0, doc: "how many of the viewer's own are being checked"
  attr :team, Team, required: true
  attr :on, :any, required: true, doc: "on/1's, where the files show"

  @doc """
  Overview's photos: up to 8 of the newest the viewer sees, each opening its page, then
  a link to every file on the tab, which counts the viewer's own still being checked.
  Nothing when there is no file to count.
  """
  def overview_files(assigns) do
    %{files: files, checking: checking} = assigns
    total = length(files) + checking

    assigns =
      assign(assigns,
        photos: files |> Enum.filter(&(&1.kind == :photo)) |> Enum.take(8),
        total: total,
        all: Format.count(total, one: "%d file", many: "All %d files")
      )

    ~H"""
    <div :if={@total > 0} id={@id} class="mb-4">
      <ul :if={@photos != []} class="file-strip">
        <li :for={file <- @photos} id={"#{@id}-#{file.id}"}>
          <.link navigate={page_path(@team, @on, file)} aria-label={file.name}>
            <.picture id={"#{@id}-#{file.id}-picture"} file={file} team={@team} on={@on} />
          </.link>
        </li>
      </ul>
      <.a id={"#{@id}-all"} navigate={tab_path(@team, @on)}>{@all}</.a>
    </div>
    """
  end
end
