defmodule Web.OnCallFormLive do
  use Web,
      {:live_view_app_layout,
       access: :team, view_events: ["validate"], member_events: ["save", "delete"]}

  alias App.Model.Member
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias App.Operation.AddOffCallTime
  alias App.Operation.ChangeOffCallTime
  alias App.ViewData.OnCallPeople
  alias App.ViewModel.OffCallTimeFormViewModel
  alias App.ViewModel.OnCallFilterViewModel
  alias Service.Format
  alias Web.Components.MemberTabs
  alias Web.OnCallText

  # Add and Change off call time (#1267), for every team with On call on. A member's is
  # their own. A team admin picks who, or opens it from a member's page, whose address adds
  # `?member=` and the `tab=` to go back to. On call's adds its `view=` and `group=`.
  # App.Model.OnCall says who can have off call time, here and again on save, since a form
  # can stay open while that changes.
  def mount(params, _session, socket) do
    if !Team.on_call?(socket.assigns.current_team), do: raise(Web.Status.NotFound)
    now = DateTime.utc_now()

    socket
    |> assign(now: now, tab: params["tab"], members: nil, time: nil, member: nil)
    |> assign(
      on_call: params |> OnCallFilterViewModel.validate() |> OnCallFilterViewModel.query()
    )
    |> open(socket.assigns.live_action, params)
    |> then(&{:ok, &1})
  end

  defp open(%{assigns: %{team_admin?: true}} = socket, :new, params) do
    %{current_team: team, now: now} = socket.assigns
    member = params["member"] && allowed!(socket, Member.find!(team, params["member"]))

    socket
    |> assign(member: member, members: OnCallPeople.choices(team, now, member))
    |> assign_add(%{member_id: member && member.id})
  end

  defp open(socket, :new, _params) do
    member = allowed!(socket, socket.assigns.current_member)
    socket |> assign(member: member) |> assign_add(%{})
  end

  defp open(socket, :edit, params) do
    team = socket.assigns.current_team
    time = OffCallTime.find(team, params["id"]) || raise(Web.Status.NotFound)
    member = allowed!(socket, Member.find!(team, time.member_id))

    socket
    |> assign(time: time, member: member, page_title: "Change off call time")
    |> assign_opened(OffCallTimeFormViewModel.change(time, team.timezone))
  end

  defp allowed!(socket, %Member{} = member) do
    %{current_team: team, now: now} = socket.assigns

    if OnCall.check_by(team, member, who(socket.assigns), now) != :ok,
      do: raise(Web.Status.NotFound)

    member
  end

  defp allowed!(_socket, nil), do: raise(Web.Status.NotFound)

  defp who(%{team_admin?: true}), do: :team_admin
  defp who(%{current_member: member}), do: member

  defp assign_add(socket, fields) do
    form = OffCallTimeFormViewModel.add(socket.assigns.now, socket.assigns.current_team.timezone)
    socket |> assign(page_title: "Add off call time") |> assign_opened(struct!(form, fields))
  end

  # `params` starts with the end the form opened with, for `follow/3` to start from.
  defp assign_opened(socket, opened) do
    socket
    |> assign(opened: opened, params: %{"until" => opened.until})
    |> assign_form(OffCallTimeFormViewModel.changeset(opened, %{}, opts(socket)))
    |> assign(until_options: until_options(opened.starts_at, socket) || [])
  end

  defp opts(%{assigns: assigns}) do
    [
      now: DateTime.utc_now(),
      timezone: assigns.current_team.timezone,
      time: assigns.time,
      members: assigns.members && Enum.map(assigns.members, & &1.id)
    ]
  end

  defp assign_form(socket, changeset),
    do: assign(socket, form: to_form(changeset, as: "off_call"))

  defp until_options(starts_at, %{assigns: %{current_team: team, now: now}}) do
    if offers = OffCallTimeFormViewModel.options(starts_at) do
      for {value, naive} <- offers do
        at =
          naive
          |> NaiveDateTime.to_date()
          |> Service.Convert.local_to_utc(NaiveDateTime.to_time(naive), team.timezone)

        {Format.datetime_coming_up(at, now, team.timezone), value}
      end
    end
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        picked: picked(assigns),
        # No paging app sees the team's off call times: they read D4H.
        here_only?: not Team.on_call_in_d4h?(assigns.current_team),
        whom: if(assigns.team_admin?, do: "them", else: "you")
      )

    ~H"""
    <.breadcrumbs>
      <:item label="On call" path={~p"/teams/#{@current_team}/on-call"} />
      <:item label={if @time, do: "Change off call", else: "Add off call"} />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p :if={@here_only? or (@team_admin? and @picked)} id="off-call-lead" class="lead measure">
      <span :if={@here_only?}>
        Your team sees this in SAR Duty. Other apps do not, so they can still contact {@whom}.
      </span>
      <span :if={@team_admin? and @picked}>
        To leave them out of everything, <.a
          id="off-call-add-away"
          navigate={~p"/teams/#{@current_team}/members/#{@picked}/standing/away/new"}
        >add an away period</.a>.
      </span>
    </p>

    <.form for={@form} id="off-call-form" class="measure" phx-change="validate" phx-submit="save">
      <.error_summary form={@form} />
      <.input
        :if={@members}
        field={@form[:member_id]}
        type="select"
        label="Member"
        prompt="Select a member"
        options={Enum.map(@members, &{&1.name, &1.id})}
      />
      <div :if={@time && @team_admin?} id="off-call-member" class="mb-6">
        <p class="label mb-1">Member</p>
        <.member_cell member={@member} team={@current_team} link={false} />
      </div>
      <.input
        :if={!@time}
        field={@form[:often]}
        type="radios"
        label="How often"
        options={[{"Once", :once}, {"Every week", :weekly}]}
      />
      <.once :if={!weekly?(@form)} form={@form} until_options={@until_options} />
      <.weekly :if={weekly?(@form)} form={@form} them?={@team_admin?} />
      <.input
        field={@form[:note]}
        label="Note (optional)"
        maxlength={OffCallTimeFormViewModel.max_note()}
      >
        Team admins see it. Leave out medical details.
      </.input>
      <.form_actions>
        <.button
          id="off-call-save"
          variant={:success}
          disabled={@viewing_as != nil}
          phx-disable-with={if @time, do: "Saving…", else: "Adding…"}
        >
          {if @time, do: "Save off call", else: "Add off call"}
        </.button>
        <.button id="off-call-cancel" navigate={cancel_path(assigns)}>Cancel</.button>
        <:trailing :if={@time}>
          <.button
            id="off-call-delete"
            type="button"
            variant={:danger}
            disabled={@viewing_as != nil}
            phx-click="delete"
            phx-disable-with="Deleting…"
            data-confirm={OnCallText.delete_question(@time, subject(assigns), @now, @current_team)}
          >
            Delete off call
          </.button>
        </:trailing>
      </.form_actions>
    </.form>
    """
  end

  # The member the form is for, or the one a team admin has picked so far.
  defp picked(%{members: nil, member: member}), do: member

  defp picked(%{members: members, form: form}), do: find(members, form[:member_id].value)

  defp find(members, id), do: Enum.find(members, &(to_string(&1.id) == to_string(id)))

  defp weekly?(form), do: to_string(form[:often].value) == "weekly"

  defp subject(%{member: member} = assigns),
    do: if(own?(assigns, member), do: :you, else: member.name)

  defp own?(%{current_member: %Member{id: id}}, %Member{id: id}), do: true
  defp own?(_assigns, _member), do: false

  attr :form, Phoenix.HTML.Form, required: true
  attr :until_options, :list, required: true, doc: "`{label, value}`, the three offers"

  defp once(assigns) do
    ~H"""
    <.input field={@form[:starts_at]} type="datetime-local" label="Start" />
    <.input
      field={@form[:until]}
      type="radios"
      label="Until"
      options={@until_options ++ [{"Another time", OffCallTimeFormViewModel.another()}]}
    />
    <.input
      :if={@form[:until].value == OffCallTimeFormViewModel.another()}
      field={@form[:ends_at]}
      type="datetime-local"
      label="Off call until"
    />
    """
  end

  attr :form, Phoenix.HTML.Form, required: true
  attr :them?, :boolean, required: true, doc: "a team admin's form, about someone else"

  defp weekly(assigns) do
    ~H"""
    <.days_field field={@form[:days]} />
    <div class="grid md:grid-cols-2 gap-x-6">
      <.input field={@form[:start_time]} type="time" label="Start" />
      <.input field={@form[:finish_time]} type="time" label="Finish" />
    </div>
    <.input field={@form[:last_on]} type="date" label="Last day">
      <%= cond do %>
        <% overnight?(@form) -> %>
          The last night starts on this day.
        <% @them? -> %>
          They are on call again after this day.
        <% true -> %>
          You are on call again after this day.
      <% end %>
    </.input>
    """
  end

  defp overnight?(form) do
    case {time(form[:start_time].value), time(form[:finish_time].value)} do
      {%Time{} = start, %Time{} = finish} -> OffCallTime.overnight?(start, finish)
      _blank -> false
    end
  end

  defp time(value) do
    case Ecto.Type.cast(:time, value) do
      {:ok, time} -> time
      :error -> nil
    end
  end

  attr :field, Phoenix.HTML.FormField, required: true

  # The hidden box sends the field with no day checked. The first day has the field's id,
  # so the error summary's link lands on it, as with radios.
  defp days_field(assigns) do
    %{field: field} = assigns
    show? = Phoenix.Component.used_input?(field) or field.form.source.action == :insert

    assigns =
      assign(assigns,
        errors: if(show?, do: Enum.map(field.errors, &translate_error/1), else: []),
        checked: field.value |> List.wrap() |> Enum.map(&to_string/1)
      )

    ~H"""
    <fieldset id={"#{@field.id}-choices"} class={["mb-6", @errors != [] && "field-error"]}>
      <legend class="label mb-1">Days</legend>
      <.error :for={message <- @errors}>{message}</.error>
      <input type="hidden" name={"#{@field.name}[]"} value="" />
      <div class="grid grid-cols-4 gap-x-2 max-w-xs">
        <label :for={day <- 1..7} class="choice">
          <input
            type="checkbox"
            id={if day == 1, do: @field.id, else: "#{@field.id}_#{day}"}
            name={"#{@field.name}[]"}
            value={day}
            checked={to_string(day) in @checked}
          />
          <span>{Format.weekday_short(day)}</span>
        </label>
      </div>
    </fieldset>
    """
  end

  def handle_event("validate", %{"off_call" => typed}, socket) do
    %{opened: opened, params: was, until_options: options} = socket.assigns
    params = merge_typed(was, typed)

    params =
      if is_map_key(typed, "starts_at"),
        do: OffCallTimeFormViewModel.follow(params, was, opts(socket)),
        else: params

    changeset = OffCallTimeFormViewModel.changeset(opened, params, opts(socket))

    socket
    |> assign(
      params: params,
      until_options: until_options(params["starts_at"], socket) || options
    )
    |> assign_form(Map.put(changeset, :action, :validate))
    |> then(&{:noreply, &1})
  end

  def handle_event("save", %{"off_call" => typed}, socket) do
    params = merge_typed(socket.assigns.params, typed)

    case OffCallTimeFormViewModel.validate(socket.assigns.opened, params, opts(socket)) do
      {:ok, form} ->
        {:noreply, save(socket, form)}

      {:error, changeset} ->
        {:noreply, socket |> assign(params: params) |> assign_form(changeset)}
    end
  end

  def handle_event("delete", _params, socket) do
    %{current_team: team, current_user: user, time: time} = socket.assigns

    result = ChangeOffCallTime.delete(team, time.id, who(socket.assigns), user)
    {:noreply, saved(socket, result, socket.assigns.member, "Off call time deleted.")}
  end

  # The boxes for Once and Every week take turns, and each keeps what was typed. LiveView
  # sends `_unused_` beside a box nobody has touched, and leaves it out once someone has.
  defp merge_typed(was, typed) do
    touched = for {field, _value} <- typed, do: "_unused_#{field}"
    was |> Map.drop(touched) |> Map.merge(typed)
  end

  defp save(%{assigns: %{time: nil}} = socket, form) do
    %{current_team: team, current_user: user, members: members} = socket.assigns
    member = if members, do: find(members, form.member_id), else: socket.assigns.member
    fields = OffCallTimeFormViewModel.fields(form, opts(socket))

    result = AddOffCallTime.call(team, member.id, fields, who(socket.assigns), user)
    saved(socket, result, member, "Off call time added.")
  end

  defp save(%{assigns: %{time: time}} = socket, form) do
    %{current_team: team, current_user: user, member: member} = socket.assigns
    fields = OffCallTimeFormViewModel.fields(form, opts(socket))

    result = ChangeOffCallTime.call(team, time.id, fields, who(socket.assigns), user)
    saved(socket, result, member, "Off call time saved.")
  end

  defp saved(socket, {:ok, _time}, member, text) do
    %{current_team: team} = socket.assigns

    path =
      if own?(socket.assigns, member),
        do: yours_path(team),
        else: MemberTabs.path(team, member, "standing")

    socket |> put_flash(:info, text) |> push_navigate(to: path)
  end

  defp saved(socket, :gone, _member, _text) do
    socket
    |> put_flash(:error, "That off call time was deleted already.")
    |> push_navigate(to: cancel_path(socket.assigns))
  end

  # The page can be gone too: On call is off, or the member is no longer on Yours.
  defp saved(socket, {:error, reason}, member, _text) do
    %{current_team: team} = assigns = socket.assigns

    path =
      cond do
        from_member?(assigns) -> cancel_path(assigns)
        reason == :off -> ~p"/teams/#{team}"
        true -> ~p"/teams/#{team}/on-call"
      end

    socket |> put_flash(:error, OnCall.refusal(reason, member)) |> push_navigate(to: path)
  end

  # Where the form was opened: a tab of the member's page, or On call.
  defp cancel_path(%{current_team: team, member: member, tab: tab} = assigns) do
    cond do
      from_member?(assigns) -> MemberTabs.path(team, member, tab || "standing")
      assigns.time -> yours_path(team)
      true -> ~p"/teams/#{team}/on-call?#{assigns.on_call}"
    end
  end

  # A team admin changes someone else's only from their Standing tab.
  defp from_member?(%{team_admin?: false}), do: false
  defp from_member?(%{member: nil}), do: false
  defp from_member?(%{time: nil}), do: true

  defp from_member?(%{tab: tab, member: member} = assigns),
    do: tab != nil or not own?(assigns, member)

  defp yours_path(team), do: ~p"/teams/#{team}/on-call?#{[view: :yours]}"
end
