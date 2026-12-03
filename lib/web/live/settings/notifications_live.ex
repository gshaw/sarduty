defmodule Web.Settings.NotificationsLive do
  use Web, :live_view_app_layout

  import Web.Components.TeamSettingsTabs

  alias App.Model.Member
  alias App.Model.TeamNotification
  alias App.Notification

  # Team settings' Notifications tab (#847): which team admins SAR Duty emails when a
  # member sends the team something, one row per notification with who gets one now.
  # Certificates and chores show only with their feature on. Each name opens its page,
  # Web.Settings.NotificationLive.
  def mount(_params, _session, socket) do
    team = socket.assigns.current_team
    team_admins = Member.get_notified_managers(team, DateTime.utc_now())

    rows =
      for kind <- Notification.kinds(team) do
        %{who: who, pick_ids: pick_ids} = TeamNotification.get_setting(team, kind)
        %{kind: kind, shown: TeamNotification.shown(kind, who, pick_ids, team_admins)}
      end

    {:ok, assign(socket, page_title: "Team settings · Notifications", rows: rows)}
  end

  def render(assigns) do
    ~H"""
    <.team_settings_tabs team={@current_team} current={:notifications} />
    <p class="lead measure">
      SAR Duty emails these people when a member sends the team something. The Dashboard lists certificates and chores too, until they are done.
    </p>

    <.table
      id="notifications"
      rows={@rows}
      row_id={&"notification-#{Notification.slug(&1.kind)}"}
      class="table-striped table-stack"
    >
      <:col :let={row} label="Notification" class="stack-title md:w-1/3">
        <.a
          id={"notification-#{Notification.slug(row.kind)}-link"}
          navigate={~p"/teams/#{@current_team}/settings/notifications/#{Notification.slug(row.kind)}"}
        >{Notification.name(row.kind)}</.a>
        <span class="hint block">{Notification.line(row.kind)}</span>
      </:col>
      <:col :let={row} label="Who gets it" class="stack-full">
        <div id={"notification-#{Notification.slug(row.kind)}-who"}>
          <.who kind={row.kind} shown={row.shown} />
        </div>
      </:col>
    </.table>
    """
  end

  attr :kind, :atom, required: true
  attr :shown, :any, required: true

  defp who(%{shown: {:picked, members}} = assigns) do
    assigns = assign(assigns, names: names(members))

    ~H"""
    {@names}
    <span :if={@kind == :get_help} class="hint block">The team contacts Get help lists.</span>
    """
  end

  defp who(%{shown: {:every, members}} = assigns) do
    assigns = assign(assigns, count: length(members), names: names(members))

    ~H"""
    Every team admin ({Service.Format.number(@count)})
    <span :if={@count > 0} class="hint block">{@names}</span>
    """
  end

  defp who(%{shown: :nobody} = assigns) do
    ~H"""
    Nobody <span class="hint block">{Notification.nobody_line(@kind)}</span>
    """
  end

  defp names(members),
    do: members |> Enum.map(& &1.name) |> Service.Format.and_list()
end
