defmodule Web.EquipmentItemLive do
  use Web, {:live_view_app_layout, access: :team, view_events: ["files-choices"]}

  import Ecto.Query
  import Web.Components.ChangeHistory
  import Web.Components.CustomFields
  import Web.Components.Files

  alias App.Adapter.D4H
  alias App.Model.Check
  alias App.Model.Checklist
  alias App.Model.CustomField
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.EquipmentProblem
  alias App.Model.EquipmentRetiredReason
  alias App.Model.EquipmentUsage
  alias App.Model.RecordFile
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Operation.AddFiles
  alias App.Operation.RetireEquipmentItem
  alias App.Operation.SaveEquipmentItem
  alias App.Repo
  alias App.ViewData.ChangeHistory
  alias App.ViewData.CheckDue
  alias App.ViewData.EquipmentList
  alias App.ViewData.FilesTab
  alias Web.CheckText
  alias Web.Components.Reply
  alias Web.MarkFixed

  # An equipment item (#271), for team admins and, since Files (#1184 Part 3), members
  # too. A member sees what a team admin sees, its notes and why it was retired too (D4H
  # shows members both), but no Actions, no History, no Templates, and no field kept
  # from members; the Equipment list, and brand and place pages, stay team admins', so
  # for a member those links are plain text. See docs/members.md.
  #
  # A checklist's name in the sidebar runs it on this item, for everyone, and the Checks
  # tab lists the same checklists first, each with Run check, so nobody has to guess which
  # checklist a button would open.
  #
  # Files holds the item's own files and its model's, while the team has Files, with the
  # item's first photo at the top of the sidebar. A team admin adds them in place there
  # (Web.Components.FilesTab), and the tab follows a file added, checked, or deleted
  # elsewhere.
  def mount(%{"id" => id}, _session, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    item = team |> EquipmentItem.find!(id) |> Repo.preload(:member)
    tab = socket.assigns.live_action
    if !tab_open?(tab, team, team_admin?), do: raise(Web.Status.NotFound)

    if tab == :files and connected?(socket),
      do: Phoenix.PubSub.subscribe(App.PubSub, Team.topic(team.id))

    socket =
      socket
      |> assign(
        page_title: page_title(item, tab),
        tab: tab,
        item: item,
        entries: if(tab == :history, do: ChangeHistory.for_equipment_item(team, item), else: []),
        templates: if(team_admin?, do: templates_with(item), else: [])
      )
      |> assign_details()
      |> assign_fields()
      |> assign_files()
      |> assign_checks()

    if tab == :checks and !socket.assigns.checks_tab?, do: raise(Web.Status.NotFound)

    {:ok, socket}
  end

  defp tab_open?(:history, _team, team_admin?), do: team_admin?
  defp tab_open?(:files, team, _team_admin?), do: RecordFile.on?(team)
  defp tab_open?(:checks, team, _team_admin?), do: Team.checklists?(team)
  defp tab_open?(_tab, _team, _team_admin?), do: true

  defp assign_details(%{assigns: %{current_team: team, item: item}} = socket) do
    items = EquipmentItem.get_all(team.id)

    assign(socket,
      row: items |> EquipmentList.rows() |> Enum.find(&(&1.item.id == item.id)),
      reason: EquipmentRetiredReason.get_by_d4h_id(team, item.d4h_retired_reason_id),
      brand: item.d4h_brand_id && EquipmentBrand.get_by_d4h_id(team, item.d4h_brand_id),
      contents: Enum.filter(items, &(&1.d4h_container_id == item.d4h_equipment_id)),
      usages: EquipmentUsage.for_item(item)
    )
  end

  # A field D4H keeps from members stays a team admin's.
  defp assign_fields(socket) do
    %{current_team: team, item: item, team_admin?: team_admin?} = socket.assigns
    fields = CustomField.get_all(team.id, "equipment")

    assign(socket,
      fields?: fields != [],
      field_rows:
        CustomField.rows(fields, item.custom_values, team.timezone, restricted: team_admin?)
    )
  end

  defp assign_files(socket) do
    %{current_team: team, team_admin?: team_admin?, item: item} = socket.assigns
    files? = RecordFile.on?(team)
    model = EquipmentModel.for_item(item)
    now = DateTime.utc_now()

    assign(socket,
      model: model,
      files?: files?,
      photo: files? && RecordFile.item_photo(item, model),
      may_add_files?: AddFiles.may_add?(team, item, %{team_admin?: team_admin?}),
      who: %{
        user: socket.assigns.current_user,
        member: Reply.replier(socket.assigns, now),
        team_admin?: team_admin?
      },
      now: now
    )
  end

  # The Checks tab waits for a checklist or a check, so items nobody checks get no empty tab.
  defp assign_checks(socket) do
    %{current_team: team, item: item, tab: tab} = socket.assigns
    on? = Team.checklists?(team)
    covering = if on?, do: Checklist.covering(item), else: []
    checks? = on? and (covering != [] or Check.any_for_item?(item))

    socket
    |> assign(checklists: covering, checks_tab?: checks?, fixing: nil)
    |> assign_checklist_due()
    |> assign(out_of_service_by: if(on?, do: out_of_service_by(team, item)))
    |> assign_tab_checks(tab == :checks and checks?)
    |> assign_check_standings()
  end

  defp assign_tab_checks(%{assigns: %{item: item}} = socket, true) do
    checks = Check.for_item(item)

    assign(socket,
      problems: EquipmentProblem.open_for_item(item),
      checks: checks,
      reading_names: reading_names(checks)
    )
  end

  defp assign_tab_checks(socket, false),
    do: assign(socket, problems: [], checks: [], reading_names: [])

  defp assign_checklist_due(%{assigns: %{current_team: team, item: item}} = socket) do
    now = DateTime.utc_now()
    due = CheckDue.load(team, socket.assigns.checklists, now)

    assign(socket,
      checklist_due: Map.new(due, fn {id, entry} -> {id, CheckDue.due_for(entry, item)} end),
      today: Service.Period.today(now, team.timezone)
    )
  end

  defp run_path(team, item, checklist),
    do: ~p"/teams/#{team}/equipment/#{item.id}/checks/new?#{[checklist: checklist.id]}"

  defp sidebar_due(checklist, nil, _today),
    do: "#{Checklist.how_often_label(checklist.how_often)}."

  defp sidebar_due(checklist, due, today),
    do:
      "#{Checklist.how_often_label(checklist.how_often)}. #{Service.Format.due_words(due, today)}"

  defp next_due(nil, _today), do: nil
  defp next_due(due, today), do: Service.Format.next_due(due, today)

  defp out_of_service_by(team, %EquipmentItem{status: "unserviceable"} = item) do
    case ChangeHistory.last_status_change(team, item) do
      {:row, row_id} -> Check.by_status_row(item, row_id)
      _d4h_or_none -> nil
    end
  end

  defp out_of_service_by(_team, _item), do: nil

  defp assign_check_standings(socket) do
    %{current_team: team, team_admin?: team_admin?, checks: checks, problems: problems} =
      socket.assigns

    members =
      (Enum.map(checks, & &1.member) ++ Enum.map(problems, & &1.check.member))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq_by(& &1.id)

    assign(socket,
      check_standings: Standing.visible_by_member(team, members, DateTime.utc_now(), team_admin?)
    )
  end

  defp reading_names(checks) do
    checks
    |> Enum.flat_map(fn check -> Enum.map(check.readings, & &1["name"]) end)
    |> Enum.uniq_by(&Checklist.line_key/1)
  end

  defp reading_value(check, name) do
    key = Checklist.line_key(name)

    Enum.find_value(check.readings, fn %{"name" => n, "value" => v} ->
      Checklist.line_key(n) == key && CheckText.reading(v)
    end)
  end

  defp reassign_checks(socket) do
    fixing = socket.assigns.fixing
    socket |> assign_checks() |> assign(fixing: fixing)
  end

  defp page_title(item, :activities), do: item.title
  defp page_title(item, :checks), do: "#{item.title} · Checks"
  defp page_title(item, :fields), do: "#{item.title} · Fields"
  defp page_title(item, :files), do: "#{item.title} · Files"
  defp page_title(item, :history), do: "#{item.title} · History"

  def handle_params(params, _uri, %{assigns: %{tab: :files}} = socket),
    do: {:noreply, socket |> assign(page_params: params) |> load_files()}

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  defp load_files(socket) do
    %{current_team: team, item: item, model: model, team_admin?: team_admin?, now: now} =
      socket.assigns

    files = tab_files(item, model, socket.assigns)
    added_by = added_by(files, team, now)
    for = for_labels(files, item)
    options = FilesTab.options(socket.assigns.page_params, team_admin?, RecordFile.item_sorts())

    assign(socket,
      photo: RecordFile.item_photo(item, model),
      files: files,
      files_added_by: added_by,
      files_for: for,
      files_options: options,
      files_shown: FilesTab.shown(files, options, %{by: &added_by[&1.id], for: &for[&1.id]})
    )
  end

  defp tab_files(item, model, %{team_admin?: team_admin?, current_user: user}),
    do:
      RecordFile.checking_on(item, model, user) ++
        RecordFile.for_item(item, model, %{team_admin?: team_admin?})

  def handle_event("files-choices", %{"files" => choices} = params, socket) do
    %{current_team: team, item: item, files_options: options} = socket.assigns
    changes = FilesTab.changes(choices, params["_target"])

    {:noreply, push_patch(socket, to: tab_path(team, on(item), FilesTab.query(options, changes)))}
  end

  def handle_event("delete", _params, socket) do
    %{current_team: team, current_user: user, item: item} = socket.assigns

    case SaveEquipmentItem.delete(team, item, user, DateTime.utc_now()) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "Deleted #{item.title}.")
         |> push_navigate(to: ~p"/teams/#{team}/equipment")}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("ask-fix", %{"id" => id}, socket), do: {:noreply, MarkFixed.ask(socket, id)}
  def handle_event("cancel-fix", _params, socket), do: {:noreply, MarkFixed.cancel(socket)}

  def handle_event("mark-fixed", params, socket) do
    socket = MarkFixed.answer(socket, params)
    item = socket.assigns.item |> Repo.reload!() |> Repo.preload(:member)
    {:noreply, socket |> assign(item: item) |> reassign_checks()}
  end

  def handle_event("return", _params, socket) do
    %{current_team: team, current_user: user, item: item} = socket.assigns

    case RetireEquipmentItem.return(team, item, user, DateTime.utc_now()) do
      {:ok, _item} ->
        {:noreply,
         socket
         |> put_flash(:info, "Returned #{item.title} to service.")
         |> push_navigate(to: ~p"/teams/#{team}/equipment/#{item.id}")}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  # Web.Components.FilesTab's: what it refused or left out, and a batch it added.
  def handle_info({:files_flash, kind, text}, socket),
    do: {:noreply, put_flash(socket, kind, text)}

  def handle_info(:files_added, socket), do: {:noreply, load_files(socket)}

  # The team's topic, which the Files tab follows: a file of the item's, or its model's.
  def handle_info({:item_files_changed, item_id, model_id}, socket) do
    %{item: item, model: model} = socket.assigns

    if item_id == item.id or (model != nil and model_id == model.id),
      do: {:noreply, load_files(socket)},
      else: {:noreply, socket}
  end

  def handle_info({:activity_changed, _id}, socket), do: {:noreply, socket}
  def handle_info({:synced, _lists}, socket), do: {:noreply, socket}
  def handle_info({:team_refreshed, _team}, socket), do: {:noreply, socket}
  def handle_info(:to_do_changed, socket), do: {:noreply, socket}

  defp templates_with(item) do
    App.Model.Template
    |> join(:inner, [k], ki in assoc(k, :template_items))
    |> where([k, ki], k.team_id == ^item.team_id and ki.equipment_item_id == ^item.id)
    |> order_by([k], asc: k.title)
    |> Repo.all()
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={@team_admin? && ~p"/teams/#{@current_team}/equipment"} />
      <:item label={@item.title} />
    </.breadcrumbs>
    <h1 class="title">{@item.title}</h1>

    <div class="content-wrapper">
      <aside class="content-1/3">
        <.link
          :if={@photo}
          id="item-photo"
          class="item-photo"
          navigate={page_path(@current_team, on(@item), @photo)}
          aria-label={@photo.name}
        >
          <img
            src={file_path(@current_team, on(@item), @photo, :show)}
            alt=""
            width={@photo.width}
            height={@photo.height}
          />
        </.link>
        <dl id="item-details">
          <dt>Status</dt>
          <dd>
            {EquipmentItem.status_label(@item.status)}
            <span :if={@out_of_service_by} id="item-status-hint" class="hint block">
              {CheckText.out_of_service_since(@out_of_service_by, @current_team)}
            </span>
          </dd>
          <dt>Where</dt>
          <dd id="item-where">{EquipmentList.where(@row)}</dd>
          <div :if={@item.status == "retired" && @item.retired_at}>
            <dt>Retired on</dt>
            <dd id="item-retired-on">
              {Service.Format.date_long(@item.retired_at, @current_team.timezone)}
            </dd>
          </div>
          <div :if={@item.status == "retired" && @reason}>
            <dt>Reason</dt>
            <dd id="item-retired-reason">{@reason.title}</dd>
          </div>
          <div :if={@item.kind}>
            <dt>Category</dt>
            <dd>{@item.kind}</dd>
          </div>
          <div :if={@item.brand}>
            <dt>Brand</dt>
            <dd id="item-brand">
              <.a
                :if={@brand && @team_admin?}
                navigate={~p"/teams/#{@current_team}/equipment/brands/#{@brand.id}"}
              >{@item.brand}</.a>
              <span :if={!(@brand && @team_admin?)}>{@item.brand}</span>
            </dd>
          </div>
          <div :if={@item.model}>
            <dt>Model</dt>
            <dd id="item-model">
              <.a
                :if={@brand && @team_admin?}
                navigate={~p"/teams/#{@current_team}/equipment/brands/#{@brand.id}"}
              >{@item.model}</.a>
              <span :if={!(@brand && @team_admin?)}>{@item.model}</span>
            </dd>
          </div>
          <div :if={@item.barcode}>
            <dt>Barcode</dt>
            <dd>{@item.barcode}</dd>
          </div>
          <div :if={@item.serial}>
            <dt>Serial number</dt>
            <dd>{@item.serial}</dd>
          </div>
          <div :if={@item.notes}>
            <dt>Notes</dt>
            <dd id="item-notes" class="whitespace-pre-line">{@item.notes}</dd>
          </div>
          <div :if={@item.expires_at}>
            <dt>Expires</dt>
            <dd>{Service.Format.date_long(@item.expires_at, @current_team.timezone)}</dd>
          </div>
          <div :if={@checklists != []}>
            <dt>Checklists</dt>
            <dd>
              <ul id="item-sidebar-checklists">
                <li :for={checklist <- @checklists} id={"item-sidebar-checklist-#{checklist.id}"}>
                  <.a navigate={run_path(@current_team, @item, checklist)}>{checklist.name}</.a>
                  <span class="hint block">{sidebar_due(
                    checklist,
                    @checklist_due[checklist.id],
                    @today
                  )}</span>
                </li>
              </ul>
            </dd>
          </div>
          <div :if={@templates != []}>
            <dt>Templates</dt>
            <dd>
              <ul>
                <li :for={template <- @templates}>
                  <.a navigate={~p"/teams/#{@current_team}/templates/#{template.id}"}>{template.title}</.a>
                </li>
              </ul>
            </dd>
          </div>
        </dl>
        <dl :if={@team_admin?}>
          <dt>Actions</dt>
          <dd>
            <ul id="item-actions" class="action-list">
              <li>
                <.a id="item-edit" navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/edit"}>Change item</.a>
              </li>
              <li :if={@fields?}>
                <.a
                  id="item-actions-change-fields"
                  navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/fields/edit"}
                >Change fields</.a>
              </li>
              <li :if={@item.status != "retired"}>
                <.a
                  id="item-retire"
                  navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/retire"}
                >Retire item</.a>
              </li>
              <li :if={@item.status == "retired"}>
                <.a
                  id="item-return"
                  href="#"
                  phx-click="return"
                  phx-disable-with="Returning…"
                  data-confirm={"Return #{@item.title} to service? It comes back In service, with the team."}
                  data-confirm-button="Return to service"
                >Return to service</.a>
              </li>
              <li :if={@checklists != []}>
                <.a
                  id="item-print-sticker"
                  href={~p"/teams/#{@current_team}/equipment/#{@item.id}/sticker/pdf"}
                >Print sticker</.a>
              </li>
              <li :if={!D4H.records?(@current_team)}>
                <.a external={true} href={D4H.equipment_url(@current_team, @item)}>Open in {@service}</.a>
              </li>
              <li>
                <.a
                  id="item-delete"
                  href="#"
                  phx-click="delete"
                  phx-disable-with="Deleting…"
                  {Web.DeleteConfirm.item(@item, RecordFile.count_on(@item))}
                >Delete item</.a>
              </li>
            </ul>
          </dd>
        </dl>
      </aside>
      <main class="content-2/3">
        <section :if={@contents != []} id="item-contents" class="mb-8">
          <h2 class="heading">Inside it</h2>
          <.row_count count={length(@contents)} noun="items" />
          <ul>
            <li :for={item <- @contents}>
              <.a navigate={~p"/teams/#{@current_team}/equipment/#{item.id}"}>{item.title}</.a>
            </li>
          </ul>
        </section>

        <%!-- Fields only when the team has D4H equipment fields (#705). --%>
        <.tabs label="Item">
          <:tab
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}"}
            current={@tab == :activities}
          >
            Activities
          </:tab>
          <:tab
            :if={@checks_tab?}
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/checks"}
            current={@tab == :checks}
          >
            Checks
          </:tab>
          <:tab
            :if={@fields? or @tab == :fields}
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/fields"}
            current={@tab == :fields}
          >
            Fields
          </:tab>
          <:tab
            :if={@files?}
            navigate={tab_path(@current_team, on(@item))}
            current={@tab == :files}
          >
            Files
          </:tab>
          <:tab
            :if={@team_admin?}
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/history"}
            current={@tab == :history}
          >
            History
          </:tab>
        </.tabs>
        <.custom_fields_table
          :if={@tab == :fields}
          id="item-fields"
          rows={@field_rows}
          fields_path={@team_admin? && ~p"/teams/#{@current_team}/settings/fields"}
        />
        <.live_component
          :if={@tab == :files}
          module={Web.Components.FilesTab}
          id="item-files-tab"
          team={@current_team}
          record={@item}
          model={@model}
          who={@who}
          viewing_as={@viewing_as}
          may_add?={@may_add_files?}
          noun="item"
          files={@files}
          shown={@files_shown}
          options={@files_options}
          added_by={@files_added_by}
          for_labels={@files_for}
        />
        <p :if={@tab == :fields and @fields? and @team_admin?} class="action">
          <.a
            id="item-fields-change"
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/fields/edit"}
          >Change fields</.a>
        </p>

        <section :if={@tab == :activities} id="item-activities">
          <h2 class="sr-only">Activities</h2>
          <.row_count count={length(@usages)} noun="activities" id="item-usages-count" />
          <.table :if={@usages != []} id="item-usages" rows={@usages} class="table-striped">
            <:col :let={usage} label="Activity">
              <.activity_cell activity={usage.activity} team={@current_team} />
            </:col>
            <:col :let={usage} label="Date" class="w-px whitespace-nowrap">
              <.date_cell activity={usage.activity} timezone={@current_team.timezone} />
            </:col>
            <:col :let={usage} label="Used" align="right" class="w-px whitespace-nowrap">
              {Web.ActivityEquipmentLive.amount(usage)}
            </:col>
          </.table>
          <p :if={@usages == []} class="hint">No activities have this item.</p>
        </section>

        <section :if={@tab == :checks} id="item-checks-tab">
          <section :if={@checklists != []} id="item-checklists" class="mb-8">
            <h2 class="heading">Checklists</h2>
            <.row_count count={length(@checklists)} noun="checklists" />
            <.table
              id="item-checklists-table"
              rows={@checklists}
              row_id={&"item-checklist-#{&1.id}"}
              class="table-striped table-stack"
            >
              <:col :let={checklist} label="Checklist" class="stack-title">
                <.a
                  :if={@team_admin?}
                  navigate={~p"/teams/#{@current_team}/checks/#{checklist.id}"}
                >{checklist.name}</.a>
                <span :if={!@team_admin?}>{checklist.name}</span>
              </:col>
              <:col :let={checklist} label="How often" class="w-1/6">
                {Checklist.how_often_label(checklist.how_often)}
              </:col>
              <:col :let={checklist} label="Next due" class="w-1/6">
                {next_due(@checklist_due[checklist.id], @today)}
              </:col>
              <:col :let={checklist} label="" align="right" class="w-px whitespace-nowrap">
                <.button
                  id={"item-checklist-#{checklist.id}-run"}
                  size={:sm}
                  navigate={run_path(@current_team, @item, checklist)}
                >
                  Run check
                </.button>
              </:col>
            </.table>
          </section>

          <section :if={@problems != []} id="item-problems" class="mb-8">
            <h2 class="heading">Open problems</h2>
            <.row_count count={length(@problems)} noun="problems" />
            <.table
              id="item-problems-table"
              rows={@problems}
              row_id={&"problem-#{&1.id}"}
              class="table-striped table-stack"
            >
              <:col :let={problem} label="Problem" class="stack-title">
                <.a navigate={
                  ~p"/teams/#{@current_team}/equipment/#{@item.id}/checks/#{problem.check_id}"
                }>{problem.line_text}</.a>
                <span class="hint block">{problem.note}</span>
              </:col>
              <:col :let={problem} label="Date" class="w-px whitespace-nowrap">
                <.date_cell value={problem.inserted_at} timezone={@current_team.timezone} />
              </:col>
              <:col :let={problem} label="Member">
                <.member_cell
                  :if={problem.check.member}
                  member={problem.check.member}
                  team={@current_team}
                  standing={@check_standings[problem.check.member.id]}
                />
              </:col>
              <:col
                :let={problem}
                :if={@team_admin?}
                label=""
                align="right"
                class="w-px whitespace-nowrap"
              >
                <.button
                  id={"problem-#{problem.id}-fix"}
                  size={:sm}
                  phx-click="ask-fix"
                  phx-value-id={problem.id}
                  phx-disable-with="Reading…"
                >
                  Mark fixed
                </.button>
              </:col>
            </.table>
            <MarkFixed.dialog fixing={@fixing} />
          </section>

          <h2 class="heading">Checks</h2>
          <p :if={@checks == []} id="item-no-checks" class="hint">No checks yet.</p>
          <.row_count count={length(@checks)} noun="checks" id="item-checks-count" />
          <.table
            :if={@checks != []}
            id="item-checks"
            rows={@checks}
            row_id={&"check-#{&1.id}"}
            class="table-striped table-stack"
          >
            <:col :let={check} label="Date" class="w-px whitespace-nowrap">
              <.date_cell value={check.inserted_at} timezone={@current_team.timezone} />
            </:col>
            <:col :let={check} label="Checklist" class="stack-title">
              <.a navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/checks/#{check.id}"}>{check.checklist_name}</.a>
            </:col>
            <:col :let={check} label="Member">
              <.member_cell
                :if={check.member}
                member={check.member}
                team={@current_team}
                standing={@check_standings[check.member.id]}
              />
            </:col>
            <:col :let={check} label="Result">{CheckText.result(check)}</:col>
            <:col :let={check} :for={name <- @reading_names} label={name} align="right">
              {reading_value(check, name)}
            </:col>
          </.table>
        </section>

        <.change_history
          :if={@tab == :history}
          id="item-history"
          entries={@entries}
          timezone={@current_team.timezone}
          since="November 2026"
        />
      </main>
    </div>
    """
  end
end
