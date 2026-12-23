defmodule Web.MeEmergencyContactsLiveTest do
  use Web.ConnCase

  import Phoenix.LiveViewTest
  import Web.OwnDetails

  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Repo

  setup :member_logged_in

  test "shows the member's copy, with no D4H read", %{conn: conn, team: team} do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/emergency-contacts")

    assert has_element?(lv, "#details_contact1_name[value='Sam Rivera']")
    refute has_element?(lv, "#details_address")
  end

  test "saves a contact straight to D4H, whole, and nothing else",
       %{conn: conn, team: team, member: member} do
    stub_d4h(team, member)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/emergency-contacts")

    lv
    |> form("#contacts-form", details: %{contact1_primary_phone: "604-555-0199"})
    |> render_submit()

    assert_redirect(lv, ~p"/teams/#{team}/me")

    assert_received {:patch, _path, body}
    assert body["primaryEmergencyContact"]["primaryPhone"] == "604-555-0199"
    assert body["primaryEmergencyContact"]["name"] == "Sam Rivera"
    refute Map.has_key?(body, "secondaryEmergencyContact")
    refute Map.has_key?(body, "deprecatedAddress")

    [row] = Repo.all(ChangeSetRow)
    assert Map.keys(row.new_value) == ["primary_emergency_contact"]
    member = Repo.reload!(member)
    assert member.primary_emergency_contact["primary_phone"] == "604-555-0199"
    assert member.address == "1 Main St"
  end

  test "a contact with anything filled in needs a name and a phone number that could be one",
       %{conn: conn, team: team, member: member} do
    phone_error = "Enter a phone number with its area code, like 604-555-1234."
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/emergency-contacts")

    for {details, error} <- [
          {%{contact1_primary_phone: ""}, phone_error},
          {%{contact1_primary_phone: "555"}, phone_error},
          {%{contact1_primary_phone: "604-555-0100", contact1_secondary_phone: "abc"},
           phone_error},
          {%{contact1_name: "", contact1_secondary_phone: ""}, "Enter the contact's name."},
          {%{contact1_name: "Sam Rivera", contact2_relation: "Parent"},
           "Enter the contact's name."}
        ] do
      lv |> form("#contacts-form", details: details) |> render_submit()
      assert has_element?(lv, "#contacts-form .error-summary", error)
    end

    assert Repo.reload!(member).primary_emergency_contact["name"] == "Sam Rivera"
  end

  test "emptying a contact removes it, and the message says so",
       %{conn: conn, team: team, member: member} do
    stub_d4h(team, member)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/emergency-contacts")

    lv
    |> form("#contacts-form",
      details: %{contact1_name: "", contact1_relation: "", contact1_primary_phone: ""}
    )
    |> render_submit()

    assert %{"info" => "Saved. Sam Rivera was removed as your emergency contact."} =
             assert_redirect(lv, ~p"/teams/#{team}/me")

    assert Repo.reload!(member).primary_emergency_contact["name"] == nil
  end

  test "a contact moved to the other place is not removed", %{conn: conn, team: team} = context do
    stub_d4h(team, context.member)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/emergency-contacts")

    lv
    |> form("#contacts-form",
      details: %{
        contact1_name: "",
        contact1_relation: "",
        contact1_primary_phone: "",
        contact2_name: "Sam Rivera",
        contact2_primary_phone: "604-555-0100"
      }
    )
    |> render_submit()

    assert %{"info" => "Your emergency contacts are saved."} =
             assert_redirect(lv, ~p"/teams/#{team}/me")
  end

  test "a team on SAR Duty Records changes emergency contacts too", %{conn: conn, member: member} do
    team =
      member.team
      |> Ecto.Changeset.change(d4h_api_host: D4H.records_host())
      |> Repo.update!()

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/emergency-contacts")

    assert has_element?(lv, "#details_contact1_name[value='Sam Rivera']")
  end
end
