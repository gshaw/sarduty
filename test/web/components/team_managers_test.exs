defmodule Web.Components.TeamManagersTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import Web.Components.TeamManagers

  alias App.Model.Member

  defp manager(id, email),
    do: %Member{
      id: id,
      name: "M#{id}",
      email: email,
      d4h_permission: 0,
      d4h_status: "OPERATIONAL"
    }

  test "a space around an email doesn't make its domain another one" do
    assigns = %{
      managers: [
        manager(1, "one@example.com"),
        manager(2, "two@example.com"),
        manager(3, "Three@Example.com "),
        manager(4, "four@elsewhere.example")
      ]
    }

    document =
      ~H|<.team_managers id="team-managers" managers={@managers} login_emails={MapSet.new()} />|
      |> rendered_to_string()
      |> LazyHTML.from_fragment()

    badges = fn id -> document |> LazyHTML.query("#manager-#{id}") |> LazyHTML.text() end

    refute badges.(3) =~ "Other email domain"
    assert badges.(4) =~ "Other email domain"
  end
end
