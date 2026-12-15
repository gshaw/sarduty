defmodule Web.CheckRunLive do
  use Web,
      {:live_view_narrow_layout,
       access: :team, view_events: ~w(pick answer all-ok validate), member_events: ["save"]}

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
  # The sticker's link is this page's address: once printed it never moves.
  def mount(%{"id" => id} = params, _session, socket) do
    team = socket.assigns.current_team
    if !Team.checklists?(team), do: raise(Web.Status.NotFound)
    item = EquipmentItem.find!(team, id)
    now = DateTime.utc_now()

    socket
    |> assign(
      page_title: "#{item.title} · Check",
      item: item,
      place: place(item),
      member: Reply.replier(socket.assigns, now),
      today: Service.Period.today(now, team.timezone),
      last_readings: Check.last_readings(item),
      closed_keys: MapSet.new()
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
      answers: %{},
      notes: %{},
      outs: %{},
      readings: %{},
      errors: %{}
    )
    |> load_problems()
  end

  defp load_problems(socket) do
    problems = EquipmentProblem.open_for_item(socket.assigns.item)
    assign(socket, problems: problems, shown: Map.new(problems, &{&1.line_key, &1}))
  end

  def handle_event("pick", %{"checklist_id" => id}, socket) do
    checklist = Enum.find(socket.assigns.checklists, &("#{&1.id}" == id))
    {:noreply, socket |> assign(closed_keys: MapSet.new()) |> pick(checklist)}
  end

  def handle_event("answer", %{"key" => key, "answer" => answer}, socket),
    do: {:noreply, update(socket, :answers, &Map.put(&1, key, answer))}

  # A line answered Problem or Skip keeps its answer, note, and box.
  def handle_event("all-ok", _params, socket) do
    keys = socket.assigns.checklist |> Checklist.check_lines() |> Enum.map(&Checklist.line_key/1)
    {:noreply, update(socket, :answers, &(keys |> Map.from_keys("ok") |> Map.merge(&1)))}
  end

  def handle_event("validate", params, socket) do
    {:noreply,
     assign(socket,
       notes: Map.get(params, "notes", socket.assigns.notes),
       outs: Map.get(params, "out", socket.assigns.outs),
       readings: Map.get(params, "readings", socket.assigns.readings)
     )}
  end

  def handle_event("save", params, socket) do
    socket =
      assign(socket,
        notes: Map.get(params, "notes", %{}),
        outs: Map.get(params, "out", %{}),
        readings: Map.get(params, "readings", %{})
      )

    %{checklist: checklist, shown: shown} = socket.assigns
    shown_ids = Map.new(shown, fn {key, problem} -> {key, problem.id} end)

    case SaveCheck.read_form(checklist, form_params(socket.assigns), shown_ids) do
      {:ok, read} ->
        form =
          Map.merge(read, %{
            checklist_id: checklist.id,
            opened_at: checklist.updated_at,
            shown: shown_ids
          })

        save(socket, form)

      {:error, errors} ->
        {:noreply, assign(socket, errors: errors)}
    end
  end

  defp form_params(%{checklist: checklist, answers: answers, notes: notes, outs: outs} = assigns) do
    readings = assigns.readings
    lines = Checklist.check_lines(checklist)

    %{
      "answers" =>
        lines
        |> Enum.with_index()
        |> Map.new(fn {line, i} ->
          key = Checklist.line_key(line)

          {key,
           %{
             "answer" => answers[key],
             "note" => notes["#{i}"] || "",
             "out_of_service" => outs["#{i}"] || "false"
           }}
        end),
      "readings" =>
        checklist.readings
        |> Enum.with_index()
        |> Map.new(fn {name, i} -> {name, readings["#{i}"] || ""} end)
    }
  end

  defp save(socket, form) do
    %{current_team: team, current_user: user, item: item, member: member, checklist: checklist} =
      socket.assigns

    case SaveCheck.call(team, item, member, user, form, DateTime.utc_now()) do
      {:ok, _check, nil} ->
        {:noreply,
         socket
         |> put_flash(:info, "Check saved.")
         |> push_navigate(to: ~p"/teams/#{team}/equipment/#{item.id}/checks")}

      {:ok, _check, error} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Check saved, but #{item.title} wasn't taken out of service. #{error}"
         )
         |> push_navigate(to: ~p"/teams/#{team}/equipment/#{item.id}/checks")}

      {:error, reason} ->
        {:noreply, refused(socket, reason, checklist)}
    end
  end

  defp refused(_socket, :off, _checklist), do: raise(Web.Status.NotFound)

  defp refused(socket, :not_covered, checklist) do
    item = Repo.reload(socket.assigns.item) || raise(Web.Status.NotFound)

    socket
    |> assign(item: item, closed_keys: MapSet.new())
    |> load_checklists(nil)
    |> put_flash(:error, "#{checklist.name} no longer covers #{item.title}.")
  end

  defp refused(socket, :changed, checklist) do
    socket
    |> assign(checklist: Checklist.get(socket.assigns.current_team, checklist.id), errors: %{})
    |> put_flash(
      :error,
      "#{checklist.name} changed while you had it open. Check its lines and save again."
    )
  end

  defp refused(socket, {:closed, keys}, _checklist) do
    socket
    |> load_problems()
    |> assign(closed_keys: MapSet.new(keys), errors: %{})
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label={@item.title} path={~p"/teams/#{@current_team}/equipment/#{@item.id}"} />
      <:item label="Check" />
    </.breadcrumbs>
    <h1 class="title">{@item.title}</h1>
    <p :if={@place != ""} id="check-place" class="lead">{@place}</p>

    <p :if={@checklist == nil} id="no-checklist" class="hint">
      No checklist covers {@item.title}.
      <.a navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}"}>Open {@item.title}</.a>
    </p>

    <.banner
      :if={@checklist && @problems != []}
      id="open-problems"
      kind={:warning}
      title={Format.count(length(@problems), one: "1 open problem", many: "%d open problems")}
    >
      <p :for={problem <- @problems} id={"open-problem-#{problem.id}"}>
        {sentence(problem.note)} {found(problem, @current_team, @today)}
      </p>
    </.banner>

    <div :if={@checklist}>
      <form id="checklist-pick" phx-change="pick" phx-submit="pick">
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

      <.form for={%{}} id="check-form" phx-change="validate" phx-submit="save">
        <.input
          :for={{name, i} <- Enum.with_index(@checklist.readings)}
          type="text"
          inputmode="decimal"
          name={"readings[#{i}]"}
          id={"check_reading_#{i}"}
          label={name}
          value={@readings["#{i}"]}
          errors={List.wrap(@errors[{:reading, name}])}
        >
          {last_reading(@last_readings, name, @current_team, @today)}
        </.input>

        <.button
          id="check-all-ok"
          type="button"
          size={:sm}
          class="mb-6"
          phx-click="all-ok"
        >
          All OK
        </.button>

        <div :for={{heading, lines} <- sections(@checklist)} class="mb-6">
          <h2 :if={heading} class="subheading">{heading}</h2>
          <.check_line
            :for={{line, i} <- lines}
            line={line}
            i={i}
            answer={@answers[Checklist.line_key(line)]}
            note={@notes["#{i}"]}
            out?={@outs["#{i}"] == "true"}
            item={@item}
            problem={@shown[Checklist.line_key(line)]}
            closed?={MapSet.member?(@closed_keys, Checklist.line_key(line))}
            error={@errors[{:line, Checklist.line_key(line)}]}
            team={@current_team}
            today={@today}
          />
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
            Save check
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

  attr :line, :string, required: true
  attr :i, :integer, required: true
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
    <fieldset id={"check-line-#{@i}"} class={["mb-4", @error && "field-error"]}>
      <legend class="label mb-1">{@line}</legend>
      <p :if={@problem} class="hint">
        Open since {day(@problem.inserted_at, @team, @today)}: {@problem.note}
      </p>
      <.error :if={@error}>{@error}</.error>
      <div class="flex gap-2" role="group" aria-label={@line}>
        <.button
          :for={{label, value} <- [{"OK", "ok"}, {"Problem", "problem"}, {"Skip", "skip"}]}
          id={"check-line-#{@i}-#{value}"}
          type="button"
          size={:sm}
          variant={pressed_variant(@answer, value)}
          aria-pressed={to_string(@answer == value)}
          phx-click="answer"
          phx-value-key={@key}
          phx-value-answer={value}
        >
          {label}
        </.button>
      </div>
      <div :if={@closed?} class="mt-2">
        <.error id={"check-line-#{@i}-closed"}>
          Marked fixed after you opened this check. If it's still wrong, say what's wrong and save again.
        </.error>
      </div>
      <p :if={@answer == "problem" and @problem} id={"check-line-#{@i}-same"} class="hint mt-2">
        The same problem as {day(@problem.inserted_at, @team, @today)}, so it isn't added twice.
      </p>
      <div :if={@answer == "problem"} class="mt-2">
        <.input
          :if={!@problem}
          type="text"
          name={"notes[#{@i}]"}
          id={"check_note_#{@i}"}
          label="What's wrong"
          value={@note}
        />
        <.input
          type="checkbox"
          name={"out[#{@i}]"}
          id={"check_out_#{@i}"}
          label={"Take #{@item.title} out of service"}
          checked={@out?}
        >
          It shows Unserviceable until a team admin returns it to service.
        </.input>
      </div>
    </fieldset>
    """
  end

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
