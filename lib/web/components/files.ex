defmodule Web.Components.Files do
  @moduledoc """
  What the pages that show a record's files share (#1184): where a file is, who added
  it, its small picture, the grid, the list, and Overview's photos. A file only team
  admins see is blurred wherever a small picture of it shows, with a lock on it, so it
  can't be read off a shared screen; its page shows it sharp. A file still being checked
  for viruses shows only to whoever added it, by its name with "Checking", and opens
  nothing. See /styles/grid-or-list.
  """

  use Phoenix.Component

  use Phoenix.VerifiedRoutes,
    endpoint: Web.Endpoint,
    router: Web.Router,
    statics: Web.static_paths()

  import Web.Components.A
  import Web.Components.Columns, only: [date_cell: 1, date_fit: 1]
  import Web.Components.Core, only: [icon: 1, badge: 1]
  import Web.Components.FilterBar, only: [filter_menu: 1]
  import Web.Components.GridOrList
  import Web.Components.Messages, only: [empty_state: 1]
  import Web.Components.PageActions
  import Web.Components.StatSwitch
  import Web.Components.Table

  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.EquipmentItem
  alias App.Model.Member
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.ViewData.FilesTab
  alias Service.Format

  @typedoc """
  Where a file shows, which its addresses hang under: an activity, or an item, whose
  page also shows its model's files.
  """
  @type on :: {:activity, integer()} | {:item, integer()}

  @doc "Where a record's files show."
  def on(%Activity{id: id}), do: {:activity, id}
  def on(%EquipmentItem{id: id}), do: {:item, id}

  @doc "The record's Files tab, with `query`'s choices."
  def tab_path(team, on, query \\ [])

  def tab_path(team, {:activity, id}, query),
    do: ~p"/teams/#{team}/activities/#{id}/files?#{query}"

  def tab_path(team, {:item, id}, query), do: ~p"/teams/#{team}/equipment/#{id}/files?#{query}"

  @doc "The file's own page, under the record it's shown on."
  def page_path(%Team{} = team, {:activity, id}, %RecordFile{id: file_id}),
    do: ~p"/teams/#{team}/activities/#{id}/files/#{file_id}"

  def page_path(%Team{} = team, {:item, id}, %RecordFile{id: file_id}),
    do: ~p"/teams/#{team}/equipment/#{id}/files/#{file_id}"

  @doc "Add files, on the record."
  def add_path(%Team{} = team, {:activity, id}), do: ~p"/teams/#{team}/activities/#{id}/files/new"
  def add_path(%Team{} = team, {:item, id}), do: ~p"/teams/#{team}/equipment/#{id}/files/new"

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
        @file.admins_only && "is-locked",
        !picture?(@file) && "is-plain",
        @class
      ]}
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

  @doc """
  The grid: a photo at its own shape with no name, and any other file as its first
  page with its name under it. Each opens the file's page, but for one still being
  checked, which shows its name and "Checking".
  """
  def file_grid(assigns) do
    ~H"""
    <ul id={@id} class="file-grid">
      <li
        :for={file <- @files}
        id={"#{@id}-#{file.id}"}
        class={["file-grid-item", file.kind == :photo && !file.checking && "is-photo"]}
      >
        <div :if={file.checking} class="file-grid-checking">
          <.picture id={"#{@id}-#{file.id}-picture"} file={file} team={@team} on={@on} />
          <span class="file-grid-name">
            {file.name}
            <.badge id={"#{@id}-#{file.id}-checking"}>Checking</.badge>
          </span>
        </div>
        <.link :if={!file.checking} navigate={page_path(@team, @on, file)} aria-label={file.name}>
          <.picture
            id={"#{@id}-#{file.id}-picture"}
            file={file}
            team={@team}
            on={@on}
            src={@src && @src.(file)}
          />
          <span :if={file.kind != :photo} class="file-grid-name">{file.name}</span>
        </.link>
      </li>
    </ul>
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
            <.badge id={"#{@id}-#{file.id}-checking"}>Checking</.badge>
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

  attr :id, :string, default: "activity-files-tab"
  attr :team, Team, required: true
  attr :on, :any, required: true, doc: "on/1's, the record's"
  attr :noun, :string, default: "activity", doc: "the record, for No files yet"
  attr :team_admin?, :boolean, required: true
  attr :may_add?, :boolean, required: true, doc: "AddFiles.may_add?/4"

  attr :files, :list,
    required: true,
    doc: "every file the viewer sees, and their own being checked"

  attr :shown, :list, required: true, doc: "what the tab's choices leave, in order"
  attr :counts, :map, required: true
  attr :options, :map, required: true, doc: "FilesTab.options/2's"
  attr :added_by, :map, required: true
  attr :for, :map, default: nil, doc: "file_list/1's, on an item"

  attr :primary, :boolean,
    required: true,
    doc: "whether the page has no blue or green button of its own, so Add files is blue"

  @doc """
  A record's Files tab: counts that filter by kind, then Sort by (Grid only), Access
  (team admins), and Grid or List, then the files. Every choice rides in the address,
  and the menus send `files-choices` to the page.
  """
  def files_tab(assigns) do
    %{team: team, on: on, options: options} = assigns
    path = fn changes -> tab_path(team, on, FilesTab.query(options, changes)) end
    choices = %{"sort" => FilesTab.shown_sort(options), "access" => options.access || ""}
    assigns = assign(assigns, path: path, form: to_form(choices, as: :files))

    ~H"""
    <section id={@id}>
      <.page_actions id="files-actions" primary={@primary}>
        <:action :if={@may_add?} id="files-add" navigate={add_path(@team, @on)}>
          Add files
        </:action>
      </.page_actions>
      <.stat_switch id="files-kinds" label="Kind">
        <:view
          id="files-kind-all"
          patch={@path.(kind: nil)}
          current={@options.kind == nil}
          count={@counts.all}
        >
          All
        </:view>
        <:view
          id="files-kind-photos"
          patch={@path.(kind: "photos")}
          current={@options.kind == "photos"}
          count={@counts.photos}
        >
          Photos
        </:view>
        <:view
          id="files-kind-documents"
          patch={@path.(kind: "documents")}
          current={@options.kind == "documents"}
          count={@counts.documents}
        >
          Documents
        </:view>
        <:view
          :if={@counts.other?}
          id="files-kind-other"
          patch={@path.(kind: "other")}
          current={@options.kind == "other"}
          count={@counts.other}
        >
          Other
        </:view>
      </.stat_switch>
      <div class="files-bar">
        <.form
          for={@form}
          id="files-choices"
          class="files-bar-menus"
          phx-change="files-choices"
          phx-submit="files-choices"
        >
          <.filter_menu
            :if={@options.view == :grid}
            id="files-sort"
            name="files[sort]"
            label="Sort by"
            options={FilesTab.grid_sorts()}
            value={@form[:sort].value}
            on={@form[:sort].value != "added-"}
          />
          <.filter_menu
            :if={@team_admin?}
            id="files-access"
            name="files[access]"
            label="Access"
            options={[{"All", ""}, {"Every member", "members"}, {"Team admins only", "admins"}]}
            value={@form[:access].value}
            on={@options.access != nil}
          />
        </.form>
        <.grid_or_list
          id="files-view"
          grid={@path.(view: :grid)}
          list={@path.(view: :list)}
          current={@options.view}
        />
      </div>
      <.empty_state :if={@files == []} id="files-none" title="No files yet">
        Photos and documents added to this {@noun} show here.
      </.empty_state>
      <.empty_state :if={@files != [] and @shown == []} id="files-no-match" title="No files match">
        {if @counts.all == 0,
          do: "Select All under Access to see every file.",
          else: "Select All to see every file."}
      </.empty_state>
      <.file_grid
        :if={@shown != [] and @options.view == :grid}
        id="files-grid"
        files={@shown}
        team={@team}
        on={@on}
      />
      <.file_list
        :if={@shown != [] and @options.view == :list}
        id="files-list"
        files={@shown}
        team={@team}
        on={@on}
        added_by={@added_by}
        for={@for}
        sort={@options.sort}
        path_fn={fn changes -> @path.(Keyword.take(changes, [:sort])) end}
      />
    </section>
    """
  end
end
