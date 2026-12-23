defmodule Web.Components.RemoveAccess do
  @moduledoc """
  The Remove access button in a retiring member's red banner, on a team on SAR Duty
  Records. A component, so every tab of the member's page has it. It ends on the Standing
  tab, where the next steps are. Its events skip the team pages' hook (#440), so only a
  team admin's page may render it.

  Assigns: `member` with its team, and `user`.
  """
  use Web, :live_component

  alias App.Adapter.D4H
  alias App.Operation.SetMemberAccess

  def render(assigns) do
    assigns = assign(assigns, :service, D4H.service_name(assigns.member.team))

    ~H"""
    <div>
      <.button
        id="remove-access"
        type="button"
        phx-click="remove"
        phx-target={@myself}
        phx-disable-with="Removing access…"
        data-confirm={"Remove #{@member.name}'s access to #{@service}? They cannot log in to it from now on."}
      >
        Remove access
      </.button>
    </div>
    """
  end

  def handle_event("remove", _params, socket) do
    %{member: %{team: team} = member, user: user} = socket.assigns

    {kind, text} =
      case SetMemberAccess.call(team, member, :none, user, DateTime.utc_now()) do
        {:ok, _member} ->
          {:info, "Removed #{member.name}'s access to #{D4H.service_name(team)}."}

        {:error, text} ->
          {:error, text}
      end

    {:noreply,
     socket
     |> put_flash(kind, text)
     |> push_navigate(to: ~p"/teams/#{team}/members/#{member.id}/standing")}
  end
end
