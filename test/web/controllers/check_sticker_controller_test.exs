defmodule Web.CheckStickerControllerTest do
  use Web.ConnCase

  import App.DataFixtures

  alias App.Repo

  setup %{conn: conn} do
    %{team: team, user: user} = user_with_team_fixture()
    team = team |> Ecto.Changeset.change(checklists_enabled: true) |> Repo.update!()
    truck = equipment_item_fixture(team, %{title: "Truck 1"})
    radio = equipment_item_fixture(team, %{title: "Radio 1"})
    checklist_fixture(team, %{name: "Weekly truck check", items: [truck]})
    checklist_fixture(team, %{name: "Truck lights", items: [truck]})
    %{conn: log_in_user(conn, user), team: team, truck: truck, radio: radio}
  end

  test "Print stickers and Print sticker open a PDF (#407 R44)", ctx do
    for path <- [
          ~p"/teams/#{ctx.team}/checks/stickers/pdf",
          ~p"/teams/#{ctx.team}/equipment/#{ctx.truck}/sticker/pdf"
        ] do
      conn = get(ctx.conn, path)
      assert "%PDF" <> _rest = response(conn, 200)
      assert ["application/pdf"] = get_resp_header(conn, "content-type")
      assert ["inline; " <> _] = get_resp_header(conn, "content-disposition")
    end
  end

  test "an item no checklist covers has no sticker", ctx do
    assert_error_sent 404, fn ->
      get(ctx.conn, ~p"/teams/#{ctx.team}/equipment/#{ctx.radio}/sticker/pdf")
    end
  end

  test "with Checklists off, both are not found (#407 DW1)", ctx do
    ctx.team |> Ecto.Changeset.change(checklists_enabled: false) |> Repo.update!()

    for path <- [
          ~p"/teams/#{ctx.team}/checks/stickers/pdf",
          ~p"/teams/#{ctx.team}/equipment/#{ctx.truck}/sticker/pdf"
        ] do
      assert_error_sent 404, fn -> get(ctx.conn, path) end
    end
  end

  test "a member gets neither", %{conn: conn} do
    %{team: team, user: user} = member_with_login_fixture()
    team = team |> Ecto.Changeset.change(checklists_enabled: true) |> Repo.update!()
    truck = equipment_item_fixture(team, %{title: "Truck 1"})
    checklist_fixture(team, %{name: "Weekly truck check", items: [truck]})
    conn = log_in_user(conn, user)

    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/checks/stickers/pdf") end
    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/equipment/#{truck}/sticker/pdf") end
  end
end
