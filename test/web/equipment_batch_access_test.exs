defmodule Web.EquipmentBatchAccessTest do
  # Who opens an equipment batch, reads its photos, and changes it (#1224): the members it
  # was started with and the team's admins. Everyone else 404s, and an event sent by hand
  # changes nothing. docs/members.md, "Equipment batches".
  use Web.ConnCase

  import App.DataFixtures
  import App.EquipmentBatchFixtures
  import Phoenix.LiveViewTest

  alias App.EquipmentStub
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.Member
  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.Repo

  setup %{conn: conn} do
    context = batch_team_fixture()
    truck = truck_fixture(context)
    %{team: team, crew: crew} = context
    now = DateTime.utc_now()

    {:ok, photo} =
      SaveEquipmentBatchPhoto.add(
        team,
        crew,
        truck.batch.id,
        truck.radio_case.id,
        prepared_photo(),
        now
      )

    stub = EquipmentStub.start(team)
    base = "/teams/#{team.subdomain}/equipment/batches/#{truck.batch.id}"

    crew_pages = [
      base,
      base <> "/items/#{truck.radio_case.id}",
      base <> "/items/#{truck.radio_case.id}/edit",
      base <> "/items/new?in=draft-#{truck.l1.id}",
      base <> "/scan",
      base <> "/scan-more?like=#{List.last(truck.radios).id}&in=draft-#{truck.radio_case.id}"
    ]

    admin_pages = for page <- ~w(categories review results), do: base <> "/" <> page
    photo_path = base <> "/photos/#{photo.id}"

    context
    |> Map.merge(truck)
    |> Map.merge(%{
      conn: log_in_user(conn, crew.user),
      stub: stub,
      base: base,
      photo: photo_path,
      crew_pages: crew_pages,
      admin_pages: admin_pages
    })
  end

  defp refused(conn, paths),
    do: for(path <- paths, do: assert_error_sent(404, fn -> get(conn, path) end))

  defp stop_managing(user) do
    Member
    |> Repo.get_by!(email: user.email)
    |> Ecto.Changeset.change(d4h_permission: 2)
    |> Repo.update!()
  end

  defp drafts, do: EquipmentBatchItem |> Repo.all() |> Enum.sort_by(& &1.id)

  test "the crew opens its pages and photo, and none of a team admin's (DW2)", context do
    for path <- context.crew_pages, do: assert({:ok, _lv, _html} = live(context.conn, path))
    assert context.conn |> get(context.photo) |> response(200)
    refused(context.conn, context.admin_pages)
  end

  test "a photo waits on its virus check, and needs its own batch", context do
    %{conn: conn, photo: photo} = context
    other = batch_fixture(context, %{"name" => "Other"})
    refused(conn, [String.replace(photo, "/#{context.batch.id}/", "/#{other.id}/")])
    Repo.update_all(App.Model.EquipmentBatchPhoto, set: [state: :checking])
    refused(conn, [photo])
  end

  test "a member who wasn't asked gets no page or photo", context do
    priya = crew_fixture(context.team, "Priya Nair")
    conn = log_in_user(build_conn(), priya.user)
    refused(conn, [context.photo | context.crew_pages ++ context.admin_pages])
  end

  test "another team's admin gets nothing, through their team or this one", context do
    %{user: user, team: team} = user_with_team_fixture(%{team: %{subdomain: "othersar"}})
    team |> Ecto.Changeset.change(equipment_batches_enabled: true) |> Repo.update!()
    conn = log_in_user(build_conn(), user)
    theirs = &String.replace(&1, "/teams/#{context.team.subdomain}/", "/teams/othersar/")
    refused(conn, Enum.map([context.photo | context.crew_pages ++ context.admin_pages], theirs))

    for path <- context.crew_pages, do: refute(match?(%{status: 200}, get_or_error(conn, path)))
  end

  defp get_or_error(conn, path) do
    get(conn, path)
  rescue
    _not_found -> :refused
  end

  test "everything 404s once the switch is off", context do
    context.team |> Ecto.Changeset.change(equipment_batches_enabled: false) |> Repo.update!()
    refused(context.conn, [context.photo | context.crew_pages])
    admin = log_in_user(build_conn(), context.user)
    refused(admin, context.admin_pages)
  end

  test "an open page stops for someone who can't log in or left the team", context do
    %{conn: conn, crew: crew, radio_case: radio_case, base: base, team: team} = context
    [_start, page | _rest] = context.crew_pages
    home = "/teams/#{team.subdomain}"

    for change <- [
          %{email: "new@example.com"},
          %{d4h_status: "RETIRED"},
          %{left_at: DateTime.utc_now(:second)}
        ] do
      {:ok, lv, _html} = live(conn, page)
      member = Repo.get!(Member, crew.member.id)
      saved = Map.take(member, Map.keys(change))
      member |> Ecto.Changeset.change(change) |> Repo.update!()
      render_click(lv, "pack", %{})
      assert_redirect(lv, home)
      refute Repo.reload!(radio_case).packed

      Member
      |> Repo.get!(crew.member.id)
      |> Ecto.Changeset.change(saved)
      |> Repo.update!()
    end

    assert {:ok, _lv, _html} = live(conn, base)
  end

  test "a member marked retiring loses it at once", context do
    %{conn: conn, team: team, crew: crew, crew_pages: pages} = context
    group = group_fixture(team)
    team |> Ecto.Changeset.change(retiring_d4h_group_id: group.d4h_group_id) |> Repo.update!()
    group_member_fixture(group, crew.member)
    refused(conn, [context.photo | pages])
  end

  test "View as looks, and changes nothing", context do
    %{team: team, user: user, crew: crew} = context

    conn =
      build_conn()
      |> log_in_user(user)
      |> post(~p"/teams/#{team}/members/#{crew.member}/view-as")
      |> recycle()

    before = drafts()
    [_start, page, edit, add, _scan, run] = context.crew_pages

    {:ok, lv, _html} = live(conn, page)
    for event <- ~w(pack reopen), do: render_click(lv, event, %{})
    render_submit(lv, "move", %{"to" => "start"})

    {:ok, lv, _html} = live(conn, add)
    render_submit(lv, "save", %{"form" => %{"title" => "Forged"}, "then" => "return"})

    {:ok, lv, _html} = live(conn, edit)
    render_submit(lv, "save", %{"form" => %{"title" => "Forged"}})
    render_click(lv, "delete", %{})

    {:ok, lv, _html} = live(conn, run)
    render_hook(lv, "scanned", %{"codes" => ["CR-999"]})
    render_click(lv, "undo", %{})

    assert drafts() == before
  end

  test "a team admin's event from a page they lost writes nothing", context do
    %{user: user, team: team, stub: stub, base: base, batch: batch} = context
    conn = log_in_user(build_conn(), user)
    {:ok, review, _html} = live(conn, base <> "/review")
    stop_managing(user)
    render_click(review, "send", %{})
    assert_redirect(review, "/teams/#{team.subdomain}")
    assert EquipmentStub.writes(stub) == []
    assert Repo.get!(EquipmentBatch, batch.id).status == :draft
  end

  test "a forged start from a page they lost starts nothing", context do
    %{user: user, team: team} = context
    conn = log_in_user(build_conn(), user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/batches/new")
    stop_managing(user)
    render_submit(lv, "start", %{"form" => %{"name" => "Forged", "start" => "place:70"}})
    refute Repo.get_by(EquipmentBatch, name: "Forged")
  end
end
