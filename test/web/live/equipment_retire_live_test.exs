defmodule Web.EquipmentRetireLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.EquipmentRetiredReason
  alias App.RecordsStub
  alias App.Repo

  defp stub, do: RecordsStub.stub(fn _method, _path, _body -> {200, %{"id" => 1}} end)

  defp reasons(team) do
    for {id, title} <- [{17, "Expired"}, {18, "Damage beyond repair"}, {19, "Other"}] do
      Repo.insert!(%EquipmentRetiredReason{
        team_id: team.id,
        d4h_retired_reason_id: id,
        title: title
      })
    end
  end

  defp retire_path(team, item), do: ~p"/teams/#{team}/equipment/#{item.id}/retire"

  for {kind, fixture, service} <- [
        {"D4H", :user_with_team_fixture, "D4H"},
        {"Records", :records_team_with_user_fixture, "SAR Duty Records"}
      ] do
    describe "on a #{kind} team" do
      setup %{conn: conn} do
        %{user: user, team: team} =
          case unquote(fixture) do
            :user_with_team_fixture ->
              user_with_team_fixture(%{team: %{d4h_access_key: "key"}})

            :records_team_with_user_fixture ->
              records_team_with_user_fixture(%{d4h_access_key: "sdr_key"})
          end

        %{conn: log_in_user(conn, user), team: team}
      end

      test "Retire item sends the day, reason, and note, and leaves the item's notes",
           %{conn: conn, team: team} do
        stub()
        reasons(team)

        truck =
          equipment_item_fixture(team, %{
            title: "Truck 1",
            d4h_equipment_id: 30,
            notes: "Spare battery"
          })

        {:ok, page, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}")

        assert page |> element("#item-retire") |> render() =~ retire_path(team, truck)

        {:ok, lv, _html} = live(conn, retire_path(team, truck))
        assert page_title(lv) =~ "Retire Truck 1"
        today = Service.Period.today(DateTime.utc_now(), team.timezone)
        assert has_element?(lv, ~s(#form_retired_on[value="#{today}"]))
        assert has_element?(lv, ~s(#form_d4h_retired_reason_id option[value="17"]), "Expired")

        assert has_element?(
                 lv,
                 "#retire-repairs-warning",
                 "Retiring deletes its open repairs in #{unquote(service)}."
               )

        refute has_element?(lv, "#retire-inside-warning")

        {:ok, _item_page, html} =
          lv
          |> form("#retire-form",
            form: %{retired_on: "2026-12-03", d4h_retired_reason_id: "17", note: "Cracked case"}
          )
          |> render_submit()
          |> follow_redirect(conn, ~p"/teams/#{team}/equipment/#{truck.id}")

        assert html =~ "Retired Truck 1."

        assert_received {:records, "POST", "/equipment/30/retire", body}

        assert body == %{
                 "direction" => "RETIRE",
                 "date" => "2026-12-03T07:00:00Z",
                 "reasonId" => 17,
                 "statusChangeNote" => "Cracked case"
               }

        [row] = Repo.all(ChangeSetRow)

        assert {row.action, row.status, row.d4h_record_id} ==
                 {:retire_equipment_item, :applied, 30}

        refute Map.has_key?(row.new_value, "notes")
        assert Repo.get!(EquipmentItem, truck.id).notes == "Spare battery"
      end

      test "a blank note isn't sent, and a later day is refused", %{conn: conn, team: team} do
        stub()
        item = equipment_item_fixture(team, %{title: "Old GPS", d4h_equipment_id: 31})
        {:ok, lv, _html} = live(conn, retire_path(team, item))
        refute has_element?(lv, "#form_d4h_retired_reason_id")

        later = team.timezone |> DateTime.now!() |> DateTime.to_date() |> Date.add(2)

        html =
          lv
          |> form("#retire-form", form: %{retired_on: Date.to_iso8601(later), note: ""})
          |> render_submit()

        assert html =~ "Enter today or an earlier day."
        refute_received {:records, "POST", _path, _body}

        lv
        |> form("#retire-form", form: %{retired_on: "2026-12-03", note: "  "})
        |> render_submit()

        assert_received {:records, "POST", "/equipment/31/retire", body}
        assert body == %{"direction" => "RETIRE", "date" => "2026-12-03T07:00:00Z"}
      end

      test "the items inside are counted at any depth", %{conn: conn, team: team} do
        truck = equipment_item_fixture(team, %{title: "Truck 1", d4h_equipment_id: 40})
        drawer = equipment_item_fixture(team, %{d4h_equipment_id: 41, d4h_container_id: 40})
        equipment_item_fixture(team, %{d4h_equipment_id: 42, d4h_container_id: 41})
        equipment_item_fixture(team, %{d4h_equipment_id: 43, d4h_container_id: 41})

        {:ok, lv, _html} = live(conn, retire_path(team, truck))

        assert has_element?(
                 lv,
                 "#retire-inside-warning",
                 "The 3 items inside it move out, with no location. They keep their status."
               )

        {:ok, lv, _html} = live(conn, retire_path(team, drawer))

        assert has_element?(
                 lv,
                 "#retire-inside-warning",
                 "The 2 items inside it move out, with no location. They keep their status."
               )

        lone = equipment_item_fixture(team, %{d4h_equipment_id: 44, d4h_container_id: 43})

        {:ok, lv, _html} =
          live(
            conn,
            retire_path(team, Repo.get_by!(EquipmentItem, d4h_equipment_id: 43, team_id: team.id))
          )

        assert has_element?(
                 lv,
                 "#retire-inside-warning",
                 "The 1 item inside it moves out, with no location. It keeps its status."
               )

        {:ok, lv, _html} = live(conn, retire_path(team, lone))
        refute has_element?(lv, "#retire-inside-warning")
      end

      test "a retired item shows when and why, and returns to service",
           %{conn: conn, team: team} do
        stub()
        reasons(team)

        gps =
          equipment_item_fixture(team, %{
            title: "Old GPS",
            d4h_equipment_id: 32,
            status: "retired",
            location_title: nil,
            retired_at: ~U[2026-12-03 07:00:00Z],
            d4h_retired_reason_id: 18
          })

        assert {:error, {:live_redirect, %{to: to}}} = live(conn, retire_path(team, gps))
        assert to == ~p"/teams/#{team}/equipment/#{gps.id}"

        {:ok, page, _html} = live(conn, ~p"/teams/#{team}/equipment/#{gps.id}")
        assert has_element?(page, "#item-where", "No location")
        assert has_element?(page, "#item-retired-on", "December 3, 2026")
        assert has_element?(page, "#item-retired-reason", "Damage beyond repair")
        refute has_element?(page, "#item-retire")

        link = page |> element("#item-return") |> render()
        assert link =~ "Return Old GPS to service? It comes back In service, with no location."

        page |> element("#item-return") |> render_click()
        assert_received {:records, "POST", "/equipment/32/retire", %{"direction" => "UNRETIRE"}}

        assert [%ChangeSetRow{action: :return_equipment_item, status: :applied}] =
                 Repo.all(ChangeSetRow)

        assert_redirect(page, ~p"/teams/#{team}/equipment/#{gps.id}")
      end

      test "the service's refusal shows as a toast", %{conn: conn, team: team} do
        RecordsStub.stub(fn _method, _path, _body ->
          {400, %{"title" => "Bad Request", "detail" => "The note can't hold an emoji"}}
        end)

        item = equipment_item_fixture(team, %{title: "Old GPS", d4h_equipment_id: 33})
        {:ok, lv, _html} = live(conn, retire_path(team, item))

        lv
        |> form("#retire-form", form: %{retired_on: "2026-12-03", note: "Cracked 💥"})
        |> render_submit()

        assert has_element?(lv, ".toast-error", "The note can't hold an emoji")
        assert Repo.get!(EquipmentItem, item.id).status == "operational"
      end
    end
  end

  test "Retire item closes the item's open problems (#407 DW8)", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "key"}})
    stub()
    reasons(team)
    truck = equipment_item_fixture(team, %{title: "Truck 1", d4h_equipment_id: 30})

    checklist =
      checklist_fixture(team, %{name: "Weekly truck check", items: [truck], lines: "Lights"})

    check_fixture(truck, checklist, member_fixture(team), %{
      answers: %{"Lights" => {:problem, "Left signal out"}}
    })

    [problem] = EquipmentProblem.open_for_item(truck)
    conn = log_in_user(conn, user)
    {:ok, lv, _html} = live(conn, retire_path(team, truck))

    lv
    |> form("#retire-form", form: %{retired_on: "2026-12-03", d4h_retired_reason_id: "17"})
    |> render_submit()

    assert %{closed_as: :retired, closed_at: %DateTime{}} = Repo.reload!(problem)
  end

  test "a member who logs in is refused Retire item", %{conn: conn} do
    %{team: team, user: user} = member_with_login_fixture()
    item = equipment_item_fixture(team)

    conn = log_in_user(conn, user)
    assert_raise Web.Status.NotFound, fn -> live(conn, retire_path(team, item)) end
  end
end
