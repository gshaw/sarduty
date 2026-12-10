defmodule Web.Components.Files do
  @moduledoc """
  What the pages that show a record's files share (#1184): where a file is, who added
  it, its small picture, the grid, the list, and Overview's photos. A file only team
  admins see is blurred wherever a small picture of it shows, with a lock on it, so it
  can't be read off a shared screen; its page shows it sharp. See /styles/grid-or-list.
  """

  use Phoenix.Component

  use Phoenix.VerifiedRoutes,
    endpoint: Web.Endpoint,
    router: Web.Router,
    statics: Web.static_paths()

  import Web.Components.A
  import Web.Components.Columns, only: [date_cell: 1, date_fit: 1]
  import Web.Components.Core, only: [icon: 1, badge: 1]
  import Web.Components.GridOrList
  import Web.Components.Messages, only: [empty_state: 1]
  import Web.Components.StatSwitch
  import Web.Components.Table

  alias App.Model.Member
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.ViewData.FilesTab
  alias Service.Format

  @doc "The activity's Files tab, with `query`'s choices."
  def tab_path(%Team{} = team, activity_id, query \\ []),
    do: ~p"/teams/#{team}/activities/#{activity_id}/files?#{query}"

  @doc "The file's own page."
  def page_path(%Team{} = team, %RecordFile{id: id, activity_id: activity_id}),
    do: ~p"/teams/#{team}/activities/#{activity_id}/files/#{id}"

  @doc "Add files, on an activity."
  def add_path(%Team{} = team, activity_id),
    do: ~p"/teams/#{team}/activities/#{activity_id}/files/new"

  @doc """
  One of the file's variants, for an `<img>`, a frame, or a link: `:tile`, `:show`, or
  `:original`. `download: true` sends the original as an attachment.
  """
  def file_path(%Team{} = team, %RecordFile{} = file, variant, opts \\ [])
      when variant in [:tile, :show, :original] do
    query = [size: variant] ++ if(opts[:download], do: [download: 1], else: [])
    ~p"/teams/#{team}/activities/#{file.activity_id}/files/#{file.id}/file?#{query}"
  end

  @doc """
  Who added each file, as people read it, by the file's id: the member's name, or for a
  team admin with no member row, who their login is on the team (Member.name_for_user/3).
  Nil when neither is left. Needs `member` and `added_by_user` loaded.
  """
  def added_by(files, %Team{} = team, now) do
    logins = logins(files, team, now)

    Map.new(files, fn
      %RecordFile{member: %Member{name: name}} = file -> {file.id, name}
      file -> {file.id, logins[file.added_by_user_id]}
    end)
  end

  # Who each login is on the team, once each, for the files a team admin with no member
  # row added.
  defp logins(files, team, now) do
    users = for %RecordFile{member: nil, added_by_user: user} <- files, uniq: true, do: user
    Map.new(users, &{&1 && &1.id, Member.name_for_user(team, &1, now)})
  end

  @doc ~s(The file's size, and a PDF's pages when SAR Duty counted them: "96 KB · 2 pages".)
  def size_text(%RecordFile{size: size, pages: pages}) when is_integer(pages),
    do: "#{Format.file_size(size)} · #{Format.count(pages, one: "%d page", many: "%d pages")}"

  def size_text(%RecordFile{size: size}), do: Format.file_size(size)

  @doc "Whether the file has a picture to show: a photo, or a PDF SAR Duty could draw."
  def picture?(%RecordFile{kind: :photo}), do: true
  def picture?(%RecordFile{preview: preview}), do: preview

  attr :id, :string, required: true
  attr :file, RecordFile, required: true
  attr :team, Team, required: true
  attr :class, :string, default: nil
  attr :src, :string, default: nil, doc: "the image in place of the file's, for /styles"

  @doc """
  The file's small picture: a photo's tile, a PDF's first page, or a plain tile reading
  "PDF" for one SAR Duty couldn't draw. Blurred with a lock when only team admins see
  it.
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
        src={@src || file_path(@team, @file, :tile)}
        alt=""
        width={@file.width}
        height={@file.height}
        loading="lazy"
        decoding="async"
      />
      <span :if={!picture?(@file)} class="file-picture-type">
        <.icon name="file" />PDF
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
  attr :src, :any, default: nil, doc: "a function from a file to its image, for /styles"

  @doc """
  The grid: a photo at its own shape with no name, and any other file as its first
  page with its name under it. Each opens the file's page.
  """
  def file_grid(assigns) do
    ~H"""
    <ul id={@id} class="file-grid">
      <li
        :for={file <- @files}
        id={"#{@id}-#{file.id}"}
        class={["file-grid-item", file.kind == :photo && "is-photo"]}
      >
        <.link navigate={page_path(@team, file)} aria-label={file.name}>
          <.picture
            id={"#{@id}-#{file.id}-picture"}
            file={file}
            team={@team}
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
  attr :added_by, :map, required: true, doc: "added_by/3's names"
  attr :sort, :string, required: true
  attr :path_fn, :any, required: true, doc: "the tab's address with the sort changed"
  attr :src, :any, default: nil, doc: "a function from a file to its image, for /styles"

  @doc """
  The list: a row for each file, its small picture and name, its size, who added it,
  and when. Every header sorts it.
  """
  def file_list(assigns) do
    assigns =
      assign(assigns,
        sizes: ["999 KB", "99.9 MB"],
        names: assigns.added_by |> Map.values() |> Enum.reject(&is_nil/1) |> Enum.uniq()
      )

    ~H"""
    <.table id={@id} rows={@files} row_id={&"#{@id}-#{&1.id}"} sort={@sort} path_fn={@path_fn}>
      <:col :let={file} label="File" sorts={[{"↑", "name"}, {"↓", "name-"}]}>
        <span class="file-list-file">
          <.link navigate={page_path(@team, file)} tabindex="-1" aria-hidden="true">
            <.picture
              id={"#{@id}-#{file.id}-picture"}
              file={file}
              team={@team}
              class="is-small"
              src={@src && @src.(file)}
            />
          </.link>
          <span>
            <.a id={"#{@id}-#{file.id}-name"} navigate={page_path(@team, file)}>{file.name}</.a>
            <.badge :if={file.admins_only}>Team admins only</.badge>
          </span>
        </span>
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
  attr :team, Team, required: true
  attr :activity_id, :integer, required: true

  @doc """
  Overview's photos: up to 8 of the newest the viewer sees, each opening its page, then
  a link to every file on the tab. Nothing when the viewer sees no file.
  """
  def overview_files(assigns) do
    %{files: files} = assigns

    assigns =
      assign(assigns,
        photos: files |> Enum.filter(&(&1.kind == :photo)) |> Enum.take(8),
        all: files |> length() |> Format.count(one: "%d file", many: "All %d files")
      )

    ~H"""
    <div :if={@files != []} id={@id} class="mb-4">
      <ul :if={@photos != []} class="file-strip">
        <li :for={file <- @photos} id={"#{@id}-#{file.id}"}>
          <.link navigate={page_path(@team, file)} aria-label={file.name}>
            <.picture id={"#{@id}-#{file.id}-picture"} file={file} team={@team} />
          </.link>
        </li>
      </ul>
      <.a id={"#{@id}-all"} navigate={tab_path(@team, @activity_id)}>{@all}</.a>
    </div>
    """
  end

  attr :team, Team, required: true
  attr :activity, :map, required: true
  attr :team_admin?, :boolean, required: true
  attr :may_add?, :boolean, required: true, doc: "AddFiles.may_add?/4"
  attr :files, :list, required: true, doc: "every file the viewer sees"
  attr :shown, :list, required: true, doc: "what the tab's choices leave, in order"
  attr :counts, :map, required: true
  attr :options, :map, required: true, doc: "FilesTab.options/2's"
  attr :added_by, :map, required: true

  @doc """
  An activity's Files tab: counts that filter by kind, then Sort by (Grid only), Access
  (team admins), and Grid or List, then the files. Every choice rides in the address,
  and the menus send `files-choices` to the page.
  """
  def files_tab(assigns) do
    %{team: team, activity: activity, options: options} = assigns
    path = fn changes -> tab_path(team, activity.id, FilesTab.query(options, changes)) end
    choices = %{"sort" => FilesTab.shown_sort(options), "access" => options.access || ""}
    assigns = assign(assigns, path: path, form: to_form(choices, as: :files))

    ~H"""
    <section id="activity-files-tab">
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
      </.stat_switch>
      <div class="files-bar">
        <.form
          for={@form}
          id="files-choices"
          class="files-bar-menus"
          phx-change="files-choices"
          phx-submit="files-choices"
        >
          <div
            :if={@options.view == :grid}
            class={["filter-menu", @form[:sort].value != "added-" && "is-on"]}
          >
            <label for="files-sort" class="filter-menu-label">Sort by</label>
            <select id="files-sort" name="files[sort]">
              {Phoenix.HTML.Form.options_for_select(FilesTab.grid_sorts(), @form[:sort].value)}
            </select>
          </div>
          <div :if={@team_admin?} class={["filter-menu", @options.access && "is-on"]}>
            <label for="files-access" class="filter-menu-label">Access</label>
            <select id="files-access" name="files[access]">
              {Phoenix.HTML.Form.options_for_select(
                [{"All", ""}, {"Every member", "members"}, {"Team admins only", "admins"}],
                @form[:access].value
              )}
            </select>
          </div>
        </.form>
        <.grid_or_list
          id="files-view"
          grid={@path.(view: :grid)}
          list={@path.(view: :list)}
          current={@options.view}
        />
      </div>
      <p :if={@may_add? and @files != []} class="action">
        <.a id="files-add" navigate={add_path(@team, @activity.id)}>Add files</.a>
      </p>
      <.empty_state :if={@files == []} id="files-none" title="No files yet">
        Photos and documents added to this activity show here.
        <:action :if={@may_add?}>
          <p class="action">
            <.a id="files-none-add" navigate={add_path(@team, @activity.id)}>Add files</.a>
          </p>
        </:action>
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
      />
      <.file_list
        :if={@shown != [] and @options.view == :list}
        id="files-list"
        files={@shown}
        team={@team}
        added_by={@added_by}
        sort={@options.sort}
        path_fn={fn changes -> @path.(Keyword.take(changes, [:sort])) end}
      />
    </section>
    """
  end
end
