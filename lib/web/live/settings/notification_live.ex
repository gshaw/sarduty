defmodule Web.Settings.NotificationLive do
  use Web, :live_view_app_layout

  import Web.Components.TeamSettingsTabs

  alias App.Model.Member
  alias App.Model.TeamNotification
  alias App.Notification
  alias App.Operation.SaveTeamNotification

  # Who gets one notification (#847), /teams/:subdomain/settings/notifications/:kind:
  # every team admin, the team admins picked, or nobody. Only team admins who have logged
  # in are listed (Member.get_notified_managers/2). Save and Cancel go back to the tab.
  # A kind that isn't one, or whose feature is off, is not found.
  def mount(%{"kind" => slug}, _session, socket) do
    team = socket.assigns.current_team
    kind = Notification.from_slug(slug)
    if is_nil(kind) or not Notification.on?(team, kind), do: raise(Web.Status.NotFound)

    team_admins = Member.get_notified_managers(team, DateTime.utc_now())

    socket
    |> assign(page_title: Notification.heading(kind), kind: kind, team_admins: team_admins)
    |> assign(saved(team, kind, team_admins))
    |> assign(error: nil)
    |> then(&{:ok, &1})
  end

  defp saved(team, kind, team_admins) do
    %{who: who, pick_ids: pick_ids} = TeamNotification.get_setting(team, kind)
    allowed = Enum.map(team_admins, & &1.id)
    picked = if who == :picked, do: Enum.filter(pick_ids, &(&1 in allowed)), else: []
    [who: to_string(who || :nobody), picked: picked]
  end

  def render(assigns) do
    ~H"""
    <.team_settings_tabs team={@current_team} current={:notifications} />
    <.breadcrumbs>
      <:item label="Notifications" path={~p"/teams/#{@current_team}/settings/notifications"} />
      <:item label={Notification.name(@kind)} />
    </.breadcrumbs>
    <h2 class="heading">{@page_title}</h2>
    <p class="measure mb-6">{Notification.about(@kind)}</p>

    <.form
      for={%{}}
      as={:notification}
      id="notification-form"
      class="measure"
      phx-change="validate"
      phx-submit="save"
    >
      <fieldset id="notification-who" class={["mb-6", @error && "field-error"]}>
        <legend class="label mb-1">Who gets it</legend>
        <.error :if={@error}>{@error}</.error>
        <label class="choice mb-3">
          <input
            type="radio"
            id="notification-who-every"
            name="notification[who]"
            value="every"
            checked={@who == "every"}
          />
          <span>
            Every team admin
            <span :if={@team_admins != []} class="hint block">{every_names(@kind, @team_admins)}</span>
            <span class="hint block">Someone who becomes a team admin and logs in gets them too.</span>
          </span>
        </label>
        <label class="choice mb-3">
          <input
            type="radio"
            id="notification-who-picked"
            name="notification[who]"
            value="picked"
            checked={@who == "picked"}
          />
          <span>Team admins you pick</span>
        </label>
        <div :if={@who == "picked"} id="notification-picks" class="ml-6 mb-3">
          <input type="hidden" name="notification[member_ids][]" value="" />
          <label :for={member <- @team_admins} class="choice mb-2">
            <input
              type="checkbox"
              id={"notification-pick-#{member.id}"}
              name="notification[member_ids][]"
              value={member.id}
              checked={member.id in @picked}
            />
            <span>{member.name}</span>
          </label>
          <p class="hint">Team admins who have not logged in to SAR Duty are not listed.</p>
        </div>
        <label class="choice mb-3">
          <input
            type="radio"
            id="notification-who-nobody"
            name="notification[who]"
            value="nobody"
            checked={@who == "nobody"}
          />
          <span>
            Nobody <span class="hint block">{Notification.nobody_hint(@kind)}</span>
          </span>
        </label>
      </fieldset>
      <.form_actions>
        <.button
          id="notification-save"
          variant={:success}
          disabled={@viewing_as != nil}
          phx-disable-with="Saving…"
        >
          Save settings
        </.button>
        <.button
          id="notification-cancel"
          navigate={~p"/teams/#{@current_team}/settings/notifications"}
        >
          Cancel
        </.button>
      </.form_actions>
    </.form>
    """
  end

  # One name per email, as Every team admin sends one email per address.
  defp every_names(kind, team_admins) do
    kind
    |> TeamNotification.recipients(:every, [], team_admins)
    |> Enum.map(& &1.name)
    |> Service.Format.and_list()
  end

  def handle_event("validate", %{"notification" => params}, socket) do
    {:noreply, assign(socket, who: params["who"] || socket.assigns.who, picked: picked(params))}
  end

  def handle_event("save", %{"notification" => params}, socket) do
    %{current_team: team, kind: kind} = socket.assigns

    case SaveTeamNotification.call(team, kind, params, DateTime.utc_now()) do
      {:ok, team} ->
        socket
        |> put_flash(:info, "Notification saved.")
        |> push_navigate(to: ~p"/teams/#{team}/settings/notifications")
        |> then(&{:noreply, &1})

      {:error, message} ->
        {:noreply, assign(socket, who: params["who"], picked: picked(params), error: message)}
    end
  end

  defp picked(params), do: SaveTeamNotification.member_ids(params)
end
