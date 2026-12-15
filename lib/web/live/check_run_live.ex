defmodule Web.CheckRunLive do
  use Web,
      {:live_view_narrow_layout,
       access: :team,
       view_events: ~w(pick answer all-ok validate scanned scan_failed remove toggle),
       member_events: ["save"]}

  import Web.Components.Scanner

  alias App.Adapter.D4H
  alias App.Model.Check
  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.Team
  alias App.Operation.SaveCheck
  alias App.Repo
  alias App.ViewData.CheckDue
  alias App.ViewData.EquipmentList
  alias Service.Format
  alias Web.CheckSticker
  alias Web.CheckText
  alias Web.Components.Reply

  # Running a check (#407), /teams/:subdomain/equipment/:id/checks/new: the page an item's
  # sticker opens, on a phone, for anyone logged in to the team. Each line gets OK,
  # Problem, or Skip; a Problem on a line with no open problem says what's wrong, and its
  # box asks to take the item out of service. All OK answers every line not answered yet.
  # A check is a member's (Reply.replier/2), so someone with none sees no Save check.
  # Saving checks again under the item's lock (App.Operation.SaveCheck). See
  # docs/checklists.md.
  #
  # Check several scans more stickers onto the page, each item an entry with its own
  # answers, and Save checks saves one check per item, one at a time (R48–R54).
  #
  # A contents checklist lists what the copy says is directly inside the item first, each
  # answered Here or Missing, keyed `{:item, id}`. Its scanner reads item barcodes and
  # marks a listed item Here; it has no Check several.
  #
  # The sticker's link is this page's address: once printed it never moves.
  def mount(%{"id" => id} = params, _session, socket) do
    team = socket.assigns.current_team
    if !Team.checklists?(team), do: raise(Web.Status.NotFound)
    item = EquipmentItem.find!(team, id)
    now = DateTime.utc_now()

    socket
    |> assign(
      page_title: "Check #{item.title}",
      item: item,
      place: place(item),
      member: Reply.replier(socket.assigns, now),
      today: Service.Period.today(now, team.timezone),
      scan_failed: false
    )
    |> load_checklists(params["checklist"])
    |> then(&{:ok, &1})
  end

  defp place(item) do
    [EquipmentItem.model_label(item), EquipmentList.where_of(item)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp load_checklists(socket, wanted) do
    %{current_team: team, item: item} = socket.assigns
    checklists = Checklist.covering(item)

    due =
      team
      |> CheckDue.load(checklists, DateTime.utc_now())
      |> Map.new(fn {id, entry} -> {id, CheckDue.due_for(entry, item)} end)

    picked =
      Enum.find(checklists, &("#{&1.id}" == "#{wanted}")) ||
        checklists
        |> Enum.with_index()
        |> Enum.min_by(fn {c, i} -> {due_order(due[c.id]), i} end, fn -> {nil, nil} end)
        |> elem(0)

    socket
    |> assign(checklists: checklists, due: due)
    |> pick(picked)
  end

  defp due_order(nil), do: :infinity
  defp due_order(date), do: Date.to_gregorian_days(date)

  defp pick(socket, checklist) do
    socket
    |> assign(
      checklist: checklist,
      entries: [entry(socket.assigns.item)],
      several?: false,
      opened: MapSet.new(),
      picture: nil
    )
    |> load_contents()
  end

  defp load_contents(%{assigns: %{checklist: nil}} = socket),
    do: assign(socket, contents: [], inside: %{}, own_check: MapSet.new(), scanned: MapSet.new())

  defp load_contents(socket) do
    %{checklist: checklist, item: item} = socket.assigns
    contents = Checklist.contents(checklist, item)
    inside = EquipmentItem.inside_counts(contents)

    own_check =
      for item <- contents,
          is_map_key(inside, item.id),
          item |> Checklist.covering() |> Enum.any?(& &1.contents),
          into: MapSet.new(),
          do: item.id

    assign(socket,
      contents: contents,
      inside: inside,
      own_check: own_check,
      scanned: MapSet.new()
    )
  end

  # Notes, boxes, and readings are by position, as the form sends them.
  defp entry(item, answers \\ %{}) do
    problems = EquipmentProblem.open_for_item(item)

    %{
      item: item,
      answers: answers,
      notes: %{},
      outs: %{},
      contents_notes: %{},
      contents_outs: %{},
      readings: %{},
      errors: %{},
      message: nil,
      problems: problems,
      shown: Map.new(problems, &{EquipmentProblem.key(&1), &1}),
      closed_keys: MapSet.new(),
      last_readings: Check.last_readings(item)
    }
  end

  defp all_ok(answers, checklist, contents \\ []) do
    checklist
    |> Checklist.check_lines()
    |> Enum.map(&Checklist.line_key/1)
    |> Map.from_keys("ok")
    |> Map.merge(Map.new(contents, &{{:item, &1.id}, "here"}))
    |> Map.merge(answers)
  end

  defp update_entry(socket, id, fun) do
    update(socket, :entries, fn entries ->
      Enum.map(entries, &if("#{&1.item.id}" == "#{id}", do: fun.(&1), else: &1))
    end)
  end

  def handle_event("pick", %{"checklist_id" => id}, socket) do
    checklist = Enum.find(socket.assigns.checklists, &("#{&1.id}" == id))
    {:noreply, pick(socket, checklist)}
  end

  def handle_event("answer", %{"contents" => id, "answer" => answer}, socket)
      when answer in ["here", "missing"] do
    key = {:item, String.to_integer(id)}

    {:noreply,
     update_entry(
       socket,
       socket.assigns.item.id,
       &%{&1 | answers: Map.put(&1.answers, key, answer)}
     )}
  end

  def handle_event("answer", %{"key" => key, "answer" => answer} = params, socket) do
    id = params["item"] || socket.assigns.item.id
    {:noreply, update_entry(socket, id, &%{&1 | answers: Map.put(&1.answers, key, answer)})}
  end

  # A line answered Problem, Skip, or Missing keeps its answer, note, and box.
  def handle_event("all-ok", _params, socket) do
    %{checklist: checklist, contents: contents} = socket.assigns

    {:noreply,
     update_entry(
       socket,
       socket.assigns.item.id,
       &%{&1 | answers: all_ok(&1.answers, checklist, contents)}
     )}
  end

  def handle_event("validate", params, socket), do: {:noreply, take_fields(socket, params)}

  def handle_event(
        "scanned",
        %{"code" => code},
        %{assigns: %{checklist: %{contents: true}}} = socket
      ) do
    case scan_barcode(socket.assigns, code) do
      {:here, item} ->
        {:noreply,
         socket
         |> update_entry(socket.assigns.item.id, fn entry ->
           %{entry | answers: Map.put(entry.answers, {:item, item.id}, "here")}
         end)
         |> update(:scanned, &MapSet.put(&1, item.id))
         |> scanned(:success, "#{item.title} is here.")}

      {:error, text} ->
        {:noreply, scanned(socket, :danger, text)}
    end
  end

  def handle_event("scanned", %{"code" => code}, socket) do
    case scan(socket.assigns, code) do
      {:nothing, _item} -> {:noreply, socket}
      {{:add, text}, item} -> {:noreply, socket |> add(item) |> scanned(:success, text)}
      {{:error, text}, _item} -> {:noreply, scanned(socket, :danger, text)}
    end
  end

  def handle_event("scan_failed", _params, socket),
    do: {:noreply, assign(socket, scan_failed: true)}

  def handle_event("remove", %{"id" => id}, socket) do
    own = "#{socket.assigns.item.id}"

    {:noreply,
     update(socket, :entries, fn entries ->
       Enum.reject(entries, &("#{&1.item.id}" == id and id != own))
     end)}
  end

  def handle_event("toggle", %{"id" => id}, socket) do
    id = String.to_integer(id)

    {:noreply,
     update(socket, :opened, fn opened ->
       if MapSet.member?(opened, id), do: MapSet.delete(opened, id), else: MapSet.put(opened, id)
     end)}
  end

  def handle_event("save", params, socket) do
    socket = take_fields(socket, params)

    if socket.assigns.several?,
      do: save_several(socket),
      else: save_one(socket, hd(socket.assigns.entries))
  end

  # Barcodes on a contents checklist: an item it lists is Here; any other only says where
  # it is, and changes nothing.
  defp scan_barcode(%{current_team: team, contents: contents, item: own}, code) do
    found = EquipmentItem.find_by_code(team.id, code)

    cond do
      found == nil ->
        {:error, "No item has the barcode #{String.trim(code)}."}

      listed = Enum.find(contents, &(&1.id == found.id)) ->
        {:here, listed}

      found.id == own.id ->
        {:error, "That's #{own.title} itself."}

      found.status not in Checklist.covered_statuses() ->
        {:error,
         "#{found.title} is #{String.downcase(EquipmentItem.status_label(found.status))}, so this check doesn't list it."}

      true ->
        {:error, "#{found.title} is in #{EquipmentList.where_of(found)}."}
    end
  end

  defp scan(%{current_team: team, checklist: checklist, entries: entries, item: own}, code) do
    item = (id = CheckSticker.item_id(code, team)) && EquipmentItem.get(team, id)
    covered? = item != nil and Checklist.covers?(checklist, item)
    listed = [own.id | Enum.map(entries, & &1.item.id)]
    {CheckSticker.scan(team, checklist, item, covered?, listed), item}
  end

  defp add(socket, item) do
    checklist = socket.assigns.checklist

    entries =
      if socket.assigns.several?,
        do: socket.assigns.entries,
        else: Enum.map(socket.assigns.entries, &%{&1 | answers: all_ok(&1.answers, checklist)})

    assign(socket,
      entries: List.insert_at(entries, -1, entry(item, all_ok(%{}, checklist))),
      several?: true
    )
  end

  defp scanned(socket, kind, text) do
    socket
    |> assign(picture: %{kind: kind, text: text})
    |> push_event("scan-sound", %{sound: if(kind == :success, do: :ok, else: :error)})
  end

  # A closed item sends nothing, so it keeps what it had.
  defp take_fields(socket, params) do
    own = socket.assigns.item.id

    update(socket, :entries, fn entries ->
      Enum.map(entries, &take_entry_fields(&1, params, own))
    end)
  end

  defp take_entry_fields(entry, params, own) do
    sent =
      if entry.item.id == own,
        do: params,
        else: get_in(params, ["several", "#{entry.item.id}"]) || %{}

    %{
      entry
      | notes: Map.merge(entry.notes, Map.get(sent, "notes", %{})),
        outs: Map.merge(entry.outs, Map.get(sent, "out", %{})),
        contents_notes: Map.merge(entry.contents_notes, Map.get(sent, "contents_notes", %{})),
        contents_outs: Map.merge(entry.contents_outs, Map.get(sent, "contents_out", %{})),
        readings: Map.merge(entry.readings, Map.get(sent, "readings", %{}))
    }
  end

  defp read(entry, checklist, contents \\ []) do
    shown_ids = Map.new(entry.shown, fn {key, problem} -> {key, problem.id} end)
    params = form_params(entry, checklist, contents)

    case SaveCheck.read_form(checklist, params, shown_ids, contents) do
      {:ok, read} ->
        {:ok,
         Map.merge(read, %{
           checklist_id: checklist.id,
           opened_at: checklist.updated_at,
           shown: shown_ids,
           contents: Enum.map(contents, & &1.id)
         })}

      {:error, errors} ->
        {:error, errors}
    end
  end

  defp form_params(entry, checklist, contents) do
    lines = Checklist.check_lines(checklist)

    %{
      "contents" =>
        Map.new(contents, fn item ->
          {"#{item.id}",
           %{
             "answer" => entry.answers[{:item, item.id}],
             "note" => entry.contents_notes["#{item.id}"] || "",
             "out_of_service" => entry.contents_outs["#{item.id}"] || "false"
           }}
        end),
      "answers" =>
        lines
        |> Enum.with_index()
        |> Map.new(fn {line, i} ->
          key = Checklist.line_key(line)

          {key,
           %{
             "answer" => entry.answers[key],
             "note" => entry.notes["#{i}"] || "",
             "out_of_service" => entry.outs["#{i}"] || "false"
           }}
        end),
      "readings" =>
        checklist.readings
        |> Enum.with_index()
        |> Map.new(fn {name, i} -> {name, entry.readings["#{i}"] || ""} end)
    }
  end

  defp save_one(socket, entry) do
    case read(entry, socket.assigns.checklist, socket.assigns.contents) do
      {:ok, form} -> {:noreply, call_one(socket, entry.item, form)}
      {:error, errors} -> {:noreply, update_entry(socket, entry.item.id, &%{&1 | errors: errors})}
    end
  end

  defp call_one(socket, item, form) do
    %{current_team: team, current_user: user, member: member, checklist: checklist} =
      socket.assigns

    case SaveCheck.call(team, item, member, user, form, DateTime.utc_now()) do
      {:ok, _check, not_taken} ->
        socket
        |> saved_flash(not_taken)
        |> push_navigate(to: ~p"/teams/#{team}/equipment/#{item.id}/checks")

      {:error, reason} ->
        refused(socket, reason, checklist)
    end
  end

  defp saved_flash(socket, nil), do: put_flash(socket, :info, "Check saved.")

  defp saved_flash(socket, error) do
    put_flash(
      socket,
      :error,
      "Check saved, but #{socket.assigns.item.title} wasn't taken out of service. #{error}"
    )
  end

  defp save_several(socket) do
    %{checklist: checklist, entries: entries} = socket.assigns
    read = Enum.map(entries, &{&1, read(&1, checklist)})

    if Enum.any?(read, &match?({_entry, {:error, _errors}}, &1)) do
      {:noreply, show_errors(socket, read)}
    else
      %{current_team: team} = socket.assigns

      case SaveCheck.ready(team, checklist.id, checklist.updated_at) do
        :ok -> {:noreply, save_each(socket, read)}
        {:error, reason} -> {:noreply, refused(socket, reason, checklist)}
      end
    end
  end

  defp show_errors(socket, read) do
    entries =
      Enum.map(read, fn
        {entry, {:error, errors}} -> %{entry | errors: errors, message: nil}
        {entry, {:ok, _form}} -> %{entry | errors: %{}, message: nil}
      end)

    failed = for {entry, {:error, _}} <- read, do: entry.item.id

    assign(socket,
      entries: entries,
      opened: MapSet.union(socket.assigns.opened, MapSet.new(failed))
    )
  end

  defp save_each(socket, read) do
    {saved, failed} =
      read
      |> Enum.map(&call_each(socket.assigns, &1))
      |> Enum.split_with(&match?({_entry, {:ok, _check, _not_taken}}, &1))

    socket = put_saved(socket, saved)

    if failed == [] do
      push_navigate(socket, to: ~p"/teams/#{socket.assigns.current_team}/checks?view=yours")
    else
      failed = Enum.map(failed, &failed_entry(&1, socket.assigns.checklist))

      assign(socket,
        entries: failed,
        opened: MapSet.union(socket.assigns.opened, MapSet.new(failed, & &1.item.id)),
        picture: nil
      )
    end
  end

  defp call_each(assigns, {entry, {:ok, form}}) do
    %{current_team: team, current_user: user, member: member} = assigns
    {entry, SaveCheck.call(team, entry.item, member, user, form, DateTime.utc_now())}
  end

  defp put_saved(socket, []), do: socket

  defp put_saved(socket, saved) do
    count = saved |> length() |> Format.count(one: "Saved 1 check.", many: "Saved %d checks.")

    not_taken =
      for {entry, {:ok, _check, error}} <- saved,
          error != nil,
          do: "#{entry.item.title} wasn't taken out of service. #{error}"

    kind = if not_taken == [], do: :info, else: :error
    put_flash(socket, kind, Enum.join([count | not_taken], " "))
  end

  defp failed_entry({entry, {:error, reason}}, checklist),
    do: failed_entry(entry, reason, checklist)

  defp failed_entry(_entry, :off, _checklist), do: raise(Web.Status.NotFound)

  defp failed_entry(entry, :not_covered, checklist),
    do: %{entry | message: "#{checklist.name} no longer covers #{entry.item.title}."}

  defp failed_entry(entry, :changed, checklist),
    do: %{entry | message: changed_text(checklist)}

  defp failed_entry(entry, {:closed, keys}, _checklist) do
    fresh = entry(entry.item, entry.answers)

    %{
      entry
      | problems: fresh.problems,
        shown: fresh.shown,
        closed_keys: MapSet.new(keys),
        errors: %{},
        message: nil
    }
  end

  defp changed_text(checklist),
    do: "#{checklist.name} changed while you had it open. Check its lines and save again."

  defp refused(_socket, :off, _checklist), do: raise(Web.Status.NotFound)

  defp refused(socket, :not_covered, checklist) do
    item = Repo.reload(socket.assigns.item) || raise(Web.Status.NotFound)

    socket
    |> assign(item: item)
    |> load_checklists(nil)
    |> put_flash(:error, "#{checklist.name} no longer covers #{item.title}.")
  end

  defp refused(socket, :changed, checklist) do
    socket
    |> assign(checklist: Checklist.get(socket.assigns.current_team, checklist.id))
    |> update(:entries, fn entries -> Enum.map(entries, &%{&1 | errors: %{}}) end)
    |> put_flash(:error, changed_text(checklist))
  end

  defp refused(socket, :contents_changed, _checklist) do
    item = socket.assigns.item

    socket
    |> load_contents()
    |> update(:entries, fn entries -> Enum.map(entries, &%{&1 | errors: %{}}) end)
    |> put_flash(
      :error,
      "What #{D4H.service_name(socket.assigns.current_team)} says is in #{item.title} changed while you had it open. Check its lines and save again."
    )
  end

  defp refused(socket, {:closed, keys}, _checklist) do
    update_entry(socket, socket.assigns.item.id, fn entry ->
      failed_entry(entry, {:closed, keys}, nil)
    end)
  end

  def render(assigns) do
    assigns = assign(assigns, :own, Enum.find(assigns.entries, &(&1.item.id == assigns.item.id)))

    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={@team_admin? && ~p"/teams/#{@current_team}/equipment"} />
      <:item label={@item.title} path={~p"/teams/#{@current_team}/equipment/#{@item.id}"} />
      <:item label="Checks" path={~p"/teams/#{@current_team}/equipment/#{@item.id}/checks"} />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p :if={@place != ""} id="check-place" class="lead">{@place}</p>

    <p :if={@checklist == nil} id="no-checklist" class="hint">
      No checklist covers {@item.title}.
      <.a navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}"}>Open {@item.title}</.a>
    </p>

    <.banner
      :if={@checklist && !@several? && @own.problems != []}
      id="open-problems"
      kind={:warning}
      title={Format.count(length(@own.problems), one: "1 open problem", many: "%d open problems")}
    >
      <p :for={problem <- @own.problems} id={"open-problem-#{problem.id}"}>
        {problem_words(problem)} {found(problem, @current_team, @today)}
      </p>
    </.banner>

    <div :if={@checklist}>
      <form :if={!@several?} id="checklist-pick" phx-change="pick" phx-submit="pick">
        <.input
          type="select"
          name="checklist_id"
          id="check_checklist"
          label="Checklist"
          value={@checklist.id}
          options={Enum.map(@checklists, &{&1.name, &1.id})}
        >
          {CheckText.due_words(@due[@checklist.id], @checklist, @today)}
        </.input>
      </form>
      <div :if={@several?} id="check-checklist-name" class="mb-6">
        <p class="label">Checklist</p>
        <p>{@checklist.name}</p>
      </div>

      <div
        :if={@member && @checklist.contents}
        id="check-barcodes"
        class="hidden pointer-coarse:block mb-6"
      >
        <.qr_scanner
          id="check-barcode-scanner"
          label="Scan barcodes"
          reader={:barcode}
          variant={:secondary}
          data-continuous
        >
          <:result :if={@picture} kind={@picture.kind}>
            <p class="scanner-result-title">{@picture.text}</p>
          </:result>
        </.qr_scanner>
        <p :if={@scan_failed} id="scan-failed" class="text-danger-text mt-2">
          The camera did not start. Allow camera access.
        </p>
      </div>

      <div
        :if={@member && !@checklist.contents}
        id="check-several"
        class="hidden pointer-coarse:block mb-6"
      >
        <.qr_scanner
          id="check-scanner"
          label="Check several"
          variant={:secondary}
          hint="Hold the sticker in the square."
          data-continuous
        >
          <:result :if={@picture} kind={@picture.kind}>
            <p class="scanner-result-title">{@picture.text}</p>
          </:result>
        </.qr_scanner>
        <p :if={@scan_failed} id="scan-failed" class="text-danger-text mt-2">
          The camera did not start. Allow camera access.
        </p>
      </div>

      <.form for={%{}} id="check-form" phx-change="validate" phx-submit="save">
        <div :if={!@several?}>
          <.readings
            entry={@own}
            checklist={@checklist}
            own={@item}
            team={@current_team}
            today={@today}
          />

          <.button
            id="check-all-ok"
            type="button"
            size={:sm}
            class="mb-6"
            phx-click="all-ok"
          >
            {if @checklist.contents, do: "All here", else: "All OK"}
          </.button>

          <section :if={@checklist.contents} id="check-contents" class="mb-6">
            <h2 class="subheading">What {D4H.service_name(@current_team)} says is inside</h2>
            <p class="hint mb-4">{contents_hint(@contents, @item)}</p>
            <.contents_line
              :for={inside <- @contents}
              inside={inside}
              entry={@own}
              owner={@item}
              count={@inside[inside.id]}
              own_check?={MapSet.member?(@own_check, inside.id)}
              scanned?={MapSet.member?(@scanned, inside.id)}
              team={@current_team}
              today={@today}
            />
          </section>

          <.lines entry={@own} checklist={@checklist} own={@item} team={@current_team} today={@today} />
        </div>

        <div :if={@several?} id="check-list">
          <div
            :for={entry <- @entries}
            id={"check-item-#{entry.item.id}"}
            class={["mb-6", entry.message && "field-error"]}
          >
            <div class="flex items-center gap-2">
              <button
                type="button"
                id={"check-item-#{entry.item.id}-open"}
                class="action flex-1 text-left"
                aria-expanded={to_string(MapSet.member?(@opened, entry.item.id))}
                phx-click="toggle"
                phx-value-id={entry.item.id}
              >
                <span class="font-semibold">{entry.item.title}</span>
                <span id={"check-item-#{entry.item.id}-result"} class="hint">
                  {result_words(entry)}
                </span>
              </button>
              <.button
                :if={entry.item.id != @item.id}
                id={"check-item-#{entry.item.id}-remove"}
                type="button"
                size={:sm}
                variant={:secondary}
                phx-click="remove"
                phx-value-id={entry.item.id}
              >
                Remove
              </.button>
            </div>
            <.error :if={entry.message} id={"check-item-#{entry.item.id}-message"}>
              {entry.message}
            </.error>
            <div class="mt-2">
              <.readings
                entry={entry}
                checklist={@checklist}
                own={@item}
                team={@current_team}
                today={@today}
              />
            </div>
            <div :if={MapSet.member?(@opened, entry.item.id)} class="mt-2">
              <.lines
                entry={entry}
                checklist={@checklist}
                own={@item}
                team={@current_team}
                today={@today}
              />
            </div>
          </div>
        </div>

        <p :if={!@member} id="check-no-member" class="hint">Only members of this team save checks.</p>
        <.form_actions>
          <.button
            :if={@member}
            id="check-save"
            variant={:success}
            disabled={@viewing_as != nil}
            phx-disable-with="Saving…"
          >
            {if @several?, do: "Save checks", else: "Save check"}
          </.button>
          <.button
            id="check-cancel"
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/checks"}
          >
            Cancel
          </.button>
        </.form_actions>
      </.form>
    </div>
    """
  end

  defp result_words(entry) do
    problems = Enum.count(entry.answers, fn {_key, answer} -> answer == "problem" end)

    if problems == 0,
      do: "All OK",
      else: Format.count(problems, one: "1 problem", many: "%d problems")
  end

  defp ids(entry, own) do
    if entry.item.id == own.id,
      do: %{dash: "check", under: "check", name: & &1},
      else: %{
        dash: "check-#{entry.item.id}",
        under: "check_#{entry.item.id}",
        name: &"several[#{entry.item.id}][#{&1}]"
      }
  end

  attr :entry, :map, required: true
  attr :checklist, :map, required: true
  attr :own, :map, required: true
  attr :team, :map, required: true
  attr :today, :any, required: true

  defp readings(assigns) do
    assigns = assign(assigns, :ids, ids(assigns.entry, assigns.own))

    ~H"""
    <.input
      :for={{name, i} <- Enum.with_index(@checklist.readings)}
      type="text"
      inputmode="decimal"
      name={@ids.name.("readings") <> "[#{i}]"}
      id={"#{@ids.under}_reading_#{i}"}
      label={name}
      value={@entry.readings["#{i}"]}
      errors={List.wrap(@entry.errors[{:reading, name}])}
    >
      {last_reading(@entry.last_readings, name, @team, @today)}
    </.input>
    """
  end

  attr :entry, :map, required: true
  attr :checklist, :map, required: true
  attr :own, :map, required: true
  attr :team, :map, required: true
  attr :today, :any, required: true

  defp lines(assigns) do
    assigns = assign(assigns, :ids, ids(assigns.entry, assigns.own))

    ~H"""
    <div :for={{heading, lines} <- sections(@checklist)} class="mb-6">
      <h2 :if={heading} class="subheading">{heading}</h2>
      <.check_line
        :for={{line, i} <- lines}
        line={line}
        i={i}
        ids={@ids}
        answer={@entry.answers[Checklist.line_key(line)]}
        note={@entry.notes["#{i}"]}
        out?={@entry.outs["#{i}"] == "true"}
        item={@entry.item}
        problem={@entry.shown[Checklist.line_key(line)]}
        closed?={MapSet.member?(@entry.closed_keys, Checklist.line_key(line))}
        error={@entry.errors[{:line, Checklist.line_key(line)}]}
        team={@team}
        today={@today}
      />
    </div>
    """
  end

  attr :line, :string, required: true
  attr :i, :integer, required: true
  attr :ids, :map, required: true
  attr :answer, :string, default: nil
  attr :note, :string, default: nil
  attr :out?, :boolean, default: false
  attr :item, :map, required: true
  attr :problem, :any, default: nil, doc: "the open problem on the line the page showed"
  attr :closed?, :boolean, default: false
  attr :error, :string, default: nil
  attr :team, :map, required: true
  attr :today, :any, required: true

  defp check_line(assigns) do
    assigns = assign(assigns, :key, Checklist.line_key(assigns.line))

    ~H"""
    <fieldset id={"#{@ids.dash}-line-#{@i}"} class={["mb-4", @error && "field-error"]}>
      <legend class="label mb-1">{@line}</legend>
      <p :if={@problem} class="hint">
        Open since {day(@problem.inserted_at, @team, @today)}: {@problem.note}
      </p>
      <.error :if={@error}>{@error}</.error>
      <div class="flex gap-2" role="group" aria-label={@line}>
        <.button
          :for={{label, value} <- [{"OK", "ok"}, {"Problem", "problem"}, {"Skip", "skip"}]}
          id={"#{@ids.dash}-line-#{@i}-#{value}"}
          type="button"
          size={:sm}
          variant={pressed_variant(@answer, value)}
          aria-pressed={to_string(@answer == value)}
          phx-click="answer"
          phx-value-key={@key}
          phx-value-answer={value}
          phx-value-item={@item.id}
        >
          {label}
        </.button>
      </div>
      <div :if={@closed?} class="mt-2">
        <.error id={"#{@ids.dash}-line-#{@i}-closed"}>
          Marked fixed after you opened this check. If it's still wrong, say what's wrong and save again.
        </.error>
      </div>
      <p :if={@answer == "problem" and @problem} id={"#{@ids.dash}-line-#{@i}-same"} class="hint mt-2">
        The same problem as {day(@problem.inserted_at, @team, @today)}, so it isn't added twice.
      </p>
      <div :if={@answer == "problem"} class="mt-2">
        <.input
          :if={!@problem}
          type="text"
          name={@ids.name.("notes") <> "[#{@i}]"}
          id={"#{@ids.under}_note_#{@i}"}
          label="What's wrong"
          value={@note}
        />
        <.input
          type="checkbox"
          name={@ids.name.("out") <> "[#{@i}]"}
          id={"#{@ids.under}_out_#{@i}"}
          label={"Take #{@item.title} out of service"}
          checked={@out?}
        >
          It shows Unserviceable until a team admin returns it to service.
        </.input>
      </div>
    </fieldset>
    """
  end

  attr :inside, :map, required: true
  attr :entry, :map, required: true
  attr :owner, :map, required: true
  attr :count, :integer, default: nil
  attr :own_check?, :boolean, default: false
  attr :scanned?, :boolean, default: false
  attr :team, :map, required: true
  attr :today, :any, required: true

  defp contents_line(assigns) do
    key = {:item, assigns.inside.id}
    id = assigns.inside.id

    assigns =
      assign(assigns,
        answer: assigns.entry.answers[key],
        problem: assigns.entry.shown[key],
        closed?: MapSet.member?(assigns.entry.closed_keys, key),
        error: assigns.entry.errors[{:line, key}],
        note: assigns.entry.contents_notes["#{id}"],
        out?: assigns.entry.contents_outs["#{id}"] == "true"
      )

    ~H"""
    <fieldset id={"check-inside-#{@inside.id}"} class={["mb-4", @error && "field-error"]}>
      <legend class="label mb-1">{@inside.title}</legend>
      <p id={"check-inside-#{@inside.id}-about"} class="hint">
        {inside_words(@inside, @count, @own_check?, @scanned?)}
      </p>
      <p :if={@problem} class="hint">
        Missing since {day(@problem.inserted_at, @team, @today)}{if @problem.note != "",
          do: ": #{@problem.note}"}
      </p>
      <.error :if={@error}>{@error}</.error>
      <div class="flex gap-2" role="group" aria-label={@inside.title}>
        <.button
          :for={{label, value} <- [{"Here", "here"}, {"Missing", "missing"}]}
          id={"check-inside-#{@inside.id}-#{value}"}
          type="button"
          size={:sm}
          variant={pressed_variant(@answer, value)}
          aria-pressed={to_string(@answer == value)}
          phx-click="answer"
          phx-value-contents={@inside.id}
          phx-value-answer={value}
        >
          {label}
        </.button>
      </div>
      <div :if={@closed?} class="mt-2">
        <.error id={"check-inside-#{@inside.id}-closed"}>
          Marked fixed after you opened this check. If it's still missing, save again.
        </.error>
      </div>
      <p
        :if={@answer == "missing" and @problem}
        id={"check-inside-#{@inside.id}-same"}
        class="hint mt-2"
      >
        The same problem as {day(@problem.inserted_at, @team, @today)}, so it isn't added twice.
      </p>
      <div :if={@answer == "missing"} class="mt-2">
        <.input
          :if={!@problem}
          type="text"
          name={"contents_notes[#{@inside.id}]"}
          id={"check_inside_note_#{@inside.id}"}
          label="Where it was last (optional)"
          value={@note}
        />
        <.input
          type="checkbox"
          name={"contents_out[#{@inside.id}]"}
          id={"check_inside_out_#{@inside.id}"}
          label={"Take #{@owner.title} out of service"}
          checked={@out?}
        >
          It shows Unserviceable until a team admin returns it to service.
        </.input>
      </div>
    </fieldset>
    """
  end

  defp contents_hint([], item), do: "Nothing is inside #{item.title}."

  defp contents_hint(contents, _item) do
    contents
    |> length()
    |> Format.count(one: "1 item. ", many: "%d items. ")
    |> Kernel.<>("Scan a barcode or tap Here.")
  end

  defp inside_words(inside, count, own_check?, scanned?) do
    first =
      cond do
        count && own_check? ->
          Format.count(count,
            one: "1 item inside, on its own check",
            many: "%d items inside, on its own check"
          )

        count ->
          Format.count(count, one: "1 item inside", many: "%d items inside")

        inside.barcode not in [nil, ""] ->
          inside.barcode

        true ->
          "No barcode"
      end

    if scanned?, do: "#{first} · Scanned", else: first
  end

  defp problem_words(%{missing_item_id: nil, note: note}), do: sentence(note)

  defp problem_words(%{line_text: text, note: note}),
    do: [text, note] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.map_join(" ", &sentence/1)

  defp pressed_variant("missing", "missing"), do: :danger
  defp pressed_variant("problem", "problem"), do: :danger
  defp pressed_variant(value, value), do: :primary
  defp pressed_variant(_answer, _value), do: :default

  defp sections(checklist) do
    checklist
    |> Checklist.sections()
    |> Enum.map_reduce(0, fn {heading, lines}, i ->
      {{heading, Enum.with_index(lines, i)}, i + length(lines)}
    end)
    |> elem(0)
  end

  defp last_reading(last, name, team, today) do
    with %{value: value, at: at} <- last[Checklist.line_key(name)],
         do: "Last: #{CheckText.reading(value)} on #{day(at, team, today)}."
  end

  defp found(%{check: %{member: %{name: name}}} = problem, team, today),
    do: "#{name} found it on #{day(problem.inserted_at, team, today)}."

  defp found(problem, team, today), do: "Found on #{day(problem.inserted_at, team, today)}."

  defp day(at, team, today),
    do: at |> Service.Period.today(team.timezone) |> Format.day_in_year(today)

  defp sentence(text) do
    if String.ends_with?(text, [".", "!", "?"]), do: text, else: text <> "."
  end
end
