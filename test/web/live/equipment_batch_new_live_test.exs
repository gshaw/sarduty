defmodule Web.EquipmentBatchNewLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import App.EquipmentBatchFixtures
  import Phoenix.LiveViewTest

  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchMember
  alias App.Repo

  setup %{conn: conn} do
    context = batch_team_fixture()
    conn = log_in_user(conn, context.user)

    {:ok,
     Map.merge(context, %{conn: conn, new: ~p"/teams/#{context.team}/equipment/batches/new"})}
  end

  defp batches, do: Repo.all(EquipmentBatch)

  defp start(lv, form), do: lv |> form("#batch-form", form: form) |> render_submit()

  test "starts at a place, with the members ticked (DW1)", context do
    %{conn: conn, new: new, team: team, crew: crew} = context
    crew_fixture(team, "Priya Nair")
    {:ok, lv, _html} = live(conn, new)

    start(lv, %{name: "Truck 2", start: "place:70", members: %{crew.member.id => "true"}})

    assert [%{name: "Truck 2", start_kind: :place, start_d4h_id: 70} = batch] = batches()
    assert_redirect(lv, ~p"/teams/#{team}/equipment/batches/#{batch.id}")
    assert [%{member_id: id}] = Repo.all(EquipmentBatchMember)
    assert id == crew.member.id
  end

  test "starts at an item the team has", context do
    %{conn: conn, new: new, team: team} = context
    equipment_item_fixture(team, %{title: "Truck 1", d4h_equipment_id: 501})
    {:ok, lv, _html} = live(conn, new)
    start(lv, %{name: "Truck 1", start: "item:501"})
    assert [%{start_kind: :item, start_d4h_id: 501}] = batches()
  end

  test "starts at a place it names here, with nothing else on the team", context do
    %{conn: conn} = context
    %{team: team, user: user} = user_with_team_fixture()
    team = team |> Ecto.Changeset.change(equipment_batches_enabled: true) |> Repo.update!()
    conn = log_in_user(conn, user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/batches/new")
    assert has_element?(lv, "#batch-no-members")

    lv |> element("#batch-add-place") |> render_click()
    start(lv, %{name: "Yard", start: "new", new_place: "Yard"})

    assert [%{start_kind: :new_place, start_title: "Yard"} = batch] = batches()
    assert_redirect(lv, ~p"/teams/#{team}/equipment/batches/#{batch.id}")
  end

  test "Choose categories starts it once, and opens its categories", context do
    %{conn: conn, new: new, team: team} = context
    {:ok, lv, _html} = live(conn, new)

    {:ok, categories, _html} =
      lv
      |> form("#batch-form", form: %{name: "Truck 2", start: "place:70"})
      |> put_submitter("#batch-choose-categories")
      |> render_submit()
      |> follow_redirect(conn)

    assert [batch] = batches()
    assert page_title(categories) =~ "Choose categories"
    assert has_element?(categories, "#no-batch-items")

    assert has_element?(
             categories,
             ~s(#back-to-batch[href="/teams/#{team.subdomain}/equipment/batches/#{batch.id}"])
           )
  end

  test "needs a name and a place, and Cancel leaves nothing", context do
    %{conn: conn, new: new, team: team} = context
    {:ok, lv, _html} = live(conn, new)
    start(lv, %{name: "", start: ""})
    assert has_element?(lv, "#batch-form .field-error")
    assert has_element?(lv, ~s(#batch-cancel[href="/teams/#{team.subdomain}/equipment"]))
    assert batches() == []
  end

  test "a long list of members waits for Choose more members", context do
    %{conn: conn, new: new, team: team, crew: crew} = context
    for n <- 1..8, do: crew_fixture(team, "Crew #{n}")
    {:ok, lv, _html} = live(conn, new)
    refute has_element?(lv, "#batch-member-#{crew.member.id}")
    lv |> element("#batch-more-members") |> render_click()
    assert has_element?(lv, "#batch-member-#{crew.member.id}")
  end

  test "someone who can't log in isn't offered, and a forged one is left out", context do
    %{conn: conn, new: new, team: team} = context
    other = member_fixture(team, %{name: "No Login", email: nil})
    {:ok, lv, _html} = live(conn, new)
    refute has_element?(lv, "#batch-member-#{other.id}")

    render_submit(lv, "start", %{
      "form" => %{"name" => "A", "start" => "place:70", "members" => %{"#{other.id}" => "true"}}
    })

    assert [_batch] = batches()
    assert Repo.all(EquipmentBatchMember) == []
  end

  test "404s with the switch off, on Records, and for a member", context do
    %{conn: conn, new: new, team: team, crew: crew} = context
    member = log_in_user(build_conn(), crew.user)
    assert_error_sent 404, fn -> get(member, new) end

    team |> Ecto.Changeset.change(equipment_batches_enabled: false) |> Repo.update!()
    assert_error_sent 404, fn -> get(conn, new) end

    %{user: user, team: records} = records_team_with_user_fixture()
    records |> Ecto.Changeset.change(equipment_batches_enabled: true) |> Repo.update!()
    conn = log_in_user(build_conn(), user)
    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{records}/equipment/batches/new") end
  end
end
