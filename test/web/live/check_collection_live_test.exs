defmodule Web.CheckCollectionLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Repo

  alias App.Model.Team

  defp checklists_on(team),
    do: team |> Ecto.Changeset.change(checklists_enabled: true) |> Repo.update!()

  test "a member opens on Yours, with no Checklists tile and no Add checklist", %{conn: conn} do
    %{team: team, member: member, user: user} = member_with_login_fixture()
    team = checklists_on(team)
    item = equipment_item_fixture(team, %{title: "Truck 1"})
    checklist = checklist_fixture(team, %{name: "Weekly truck check", items: [item]})
    check = check_fixture(item, checklist, member)
    conn = log_in_user(conn, user)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/checks")
    assert has_element?(lv, "#your-checks")
    assert has_element?(lv, "#check-#{check.id}", "Weekly truck check")
    assert has_element?(lv, "#check-#{check.id}", "OK")
    refute has_element?(lv, "#checks-view-checklists")
    refute has_element?(lv, "#checklist-add")
    refute has_element?(lv, "#checks-report")
    assert has_element?(lv, "#side-nav-checks[aria-current=page]")

    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/checks?view=problems") end
    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/checks?view=checklists") end
  end

  test "a team admin opens on Checklists", %{conn: conn} do
    %{team: team, user: user} = user_with_team_fixture()
    team = checklists_on(team)
    items = for n <- 1..4, do: equipment_item_fixture(team, %{title: "Radio #{n}"})
    checklist_fixture(team, %{name: "Radio batteries", items: items})

    {:ok, lv, _html} = live(log_in_user(conn, user), ~p"/teams/#{team}/checks")
    assert has_element?(lv, "#checks-view-checklists[aria-current]")
    assert has_element?(lv, "#checklists-table", "Radio batteries")
    assert has_element?(lv, "#checklists-table", "Radio 1 and 3 more")
    assert has_element?(lv, "#checklists-table", "Every week")
    assert has_element?(lv, "#checklists-table", "Everyone")
    assert has_element?(lv, "#checklist-add")
    assert has_element?(lv, "#checks-print-stickers[href$='/checks/stickers/pdf']")
    assert has_element?(lv, "#checks-view-yours")

    report = "/teams/#{team.subdomain}/reports/checks-done"

    for view <- ~w(checklists problems) do
      {:ok, lv, _html} = live(log_in_user(conn, user), ~p"/teams/#{team}/checks?view=#{view}")

      assert has_element?(
               lv,
               "#checks-print-stickers + #checks-report[href='#{report}']",
               "Checks done"
             )

      refute has_element?(lv, "#checks-report.button-primary")
    end
  end

  describe "when checks are due (R38 to R43)" do
    setup %{conn: conn} do
      %{team: team, member: member, user: user} = member_with_login_fixture(%{name: "Avery Chen"})
      team = checklists_on(team)
      responders = group_fixture(team, %{title: "Responders"})
      group_member_fixture(responders, member)
      aed = equipment_item_fixture(team, %{title: "AED", location_title: "Hall"})
      radios = for n <- 1..4, do: equipment_item_fixture(team, %{title: "Radio #{n}"})

      aed_monthly =
        checklist_fixture(team, %{
          name: "AED monthly",
          items: [aed],
          everyone: false,
          group_id: responders.id,
          how_often: :every_4_weeks
        })

      checklist_fixture(team, %{name: "Radio batteries", items: radios})
      %{conn: log_in_user(conn, user), team: team, aed: aed, aed_monthly: aed_monthly}
    end

    test "Yours lists what's due for them, opening the run page", ctx do
      %{conn: conn, team: team, aed: aed, aed_monthly: aed_monthly} = ctx
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/checks")

      assert has_element?(lv, "#due-#{aed_monthly.id}-#{aed.id}", "Today")

      assert has_element?(
               lv,
               ~s{#due-#{aed_monthly.id}-#{aed.id} a[href="/teams/#{team.subdomain}/equipment/#{aed.id}/checks/new?checklist=#{aed_monthly.id}"]}
             )

      assert has_element?(lv, "#due-for-you-table", "Radio 4")
    end

    test "For you to do: one item opens its run page; four are one line", ctx do
      %{conn: conn, team: team, aed: aed, aed_monthly: aed_monthly} = ctx
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}")

      assert has_element?(lv, "#to-do-check-#{aed_monthly.id}", "AED monthly is due today")

      assert has_element?(
               lv,
               "#to-do-check-#{aed_monthly.id}",
               "AED · Hall. Scan its sticker, or start it here."
             )

      assert has_element?(
               lv,
               ~s{#to-do-check-#{aed_monthly.id} a[href="/teams/#{team.subdomain}/equipment/#{aed.id}/checks/new?checklist=#{aed_monthly.id}"]}
             )

      assert has_element?(lv, "#to-do-list", "Radio batteries is due for 4 items")
      assert has_element?(lv, "#to-do-list", "Radio 1 and 3 more")
    end

    test "a member outside the group gets no line for it", ctx do
      %{team: team, aed_monthly: aed_monthly} = ctx
      other = member_fixture(team, %{name: "Blake Ford", email: "blake@example.com"})
      user = App.AccountsFixtures.user_fixture(%{email: other.email})
      {:ok, lv, _html} = live(log_in_user(build_conn(), user), ~p"/teams/#{team}")
      refute has_element?(lv, "#to-do-check-#{aed_monthly.id}")
    end

    test "Checklists shows Last 12 weeks and Next due", ctx do
      %{team: team, aed_monthly: aed_monthly} = ctx
      admin = App.AccountsFixtures.user_fixture()
      manager_fixture(team, %{email: admin.email})
      {:ok, lv, _html} = live(log_in_user(build_conn(), admin), ~p"/teams/#{team}/checks")

      assert has_element?(lv, "#strip-key", "Last 12 weeks, oldest first")
      strip = lv |> element("#strip-#{aed_monthly.id}") |> render()
      assert length(String.split(strip, "<li")) == 13
      assert has_element?(lv, "#strip-#{aed_monthly.id} li", "nothing due")
      assert has_element?(lv, "#checklist-#{aed_monthly.id}", "Today")
      assert has_element?(lv, "#checklists-table", "Today, Radio 1")
    end
  end

  test "with checklists off, Checks, Add checklist, and a run page are not found", %{conn: conn} do
    %{team: team, user: user} = user_with_team_fixture()
    refute Team.checklists?(team)
    item = equipment_item_fixture(team, %{title: "Truck 1"})
    conn = log_in_user(conn, user)

    for path <- [
          ~p"/teams/#{team}/checks",
          ~p"/teams/#{team}/checks/new",
          ~p"/teams/#{team}/equipment/#{item.id}/checks/new"
        ],
        do: assert_error_sent(404, fn -> get(conn, path) end)
  end
end

defmodule Web.CheckCollectionLiveProblemsTest do
  # Problems and Mark fixed (#407 R9, R35), with Truck 1 in the D4H stub.
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.D4HChange
  alias App.Model.EquipmentProblem
  alias App.RecordsStub
  alias App.Repo

  setup %{conn: conn} do
    %{team: team, user: user} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(checklists_enabled: true, d4h_access_key: "key")
      |> Repo.update!()

    truck = equipment_item_fixture(team, %{title: "Truck 1", d4h_equipment_id: 30})

    weekly =
      checklist_fixture(team, %{
        name: "Weekly truck check",
        items: [truck],
        lines: "Tires: pressure and tread\nLights, signals, and horn\nWipers and washer fluid"
      })

    cameron = member_fixture(team, %{name: "Cameron Ruiz"})

    check =
      check_fixture(truck, weekly, cameron, %{
        at: ~U[2026-12-14 18:00:00.000000Z],
        answers: %{
          "Tires: pressure and tread" => {:problem, "Rear left tire low"},
          "Lights, signals, and horn" => {:problem, "Left signal out"}
        }
      })

    [lights, tires] = EquipmentProblem.open_for_item(truck)

    %{
      conn: log_in_user(conn, user),
      team: team,
      truck: truck,
      weekly: weekly,
      cameron: cameron,
      check: check,
      tires: tires,
      lights: lights
    }
  end

  defp stub_service(status, reply \\ fn _method, _path, _body -> {200, %{"id" => 30}} end),
    do: RecordsStub.stub(reply, %{"/equipment/30" => %{"id" => 30, "status" => status}})

  defp problems(conn, team), do: live(conn, ~p"/teams/#{team}/checks?view=problems")

  defp ask(lv, problem), do: lv |> element("#problem-#{problem.id}-fix") |> render_click()

  defp dialog_id(lv) do
    [id] = lv |> render() |> Floki.parse_document!() |> Floki.attribute("dialog", "id")
    id
  end

  defp answer(lv, choice) do
    id = dialog_id(lv)
    render_hook(lv, "mark-fixed", %{"#{id}-choice" => choice})
  end

  test "Unserviceable: the confirm names the other problem; Mark fixed alone sends nothing",
       ctx do
    %{conn: conn, team: team, tires: tires, lights: lights} = ctx
    stub_service("UNSERVICEABLE")
    {:ok, lv, _html} = problems(conn, team)
    assert has_element?(lv, "#problem-#{tires.id}", "Rear left tire low")

    ask(lv, tires)
    assert has_element?(lv, "dialog", "Mark “Tires: pressure and tread” fixed?")

    assert has_element?(
             lv,
             "dialog",
             "Truck 1 is Unserviceable. Its other open problem: “Lights, signals, and horn”."
           )

    assert has_element?(lv, "dialog", "Mark fixed and return to service")

    answer(lv, "fixed")
    assert has_element?(lv, "#flash-info", "Marked fixed.")
    refute_received {:records, "PATCH", _path, _body}
    assert Repo.reload!(tires).closed_as == :fixed
    refute has_element?(lv, "#problem-#{tires.id}")
    assert has_element?(lv, "#problem-#{lights.id}")
  end

  test "Mark fixed and return to service sends In service, then closes it", ctx do
    %{conn: conn, team: team, tires: tires} = ctx
    stub_service("UNSERVICEABLE")
    {:ok, lv, _html} = problems(conn, team)
    ask(lv, tires)
    answer(lv, "return")

    assert has_element?(lv, "#flash-info", "Marked fixed. Truck 1 is in service.")
    assert_received {:records, "PATCH", "/equipment/30", %{"status" => "OPERATIONAL"}}
    assert [%ChangeSet{source: :checks}] = Repo.all(ChangeSet)
    assert Repo.reload!(tires).closed_at
  end

  test "refused, the problem stays open with the service's error", ctx do
    %{conn: conn, team: team, tires: tires} = ctx
    stub_service("UNSERVICEABLE", fn _method, _path, _body -> {403, %{"message" => "No."}} end)
    {:ok, lv, _html} = problems(conn, team)
    ask(lv, tires)
    answer(lv, "return")

    assert has_element?(lv, "#flash-error")
    refute Repo.reload!(tires).closed_at
    assert has_element?(lv, "#problem-#{tires.id}")
  end

  test "with the service In service, the confirm has no return", ctx do
    %{conn: conn, team: team, tires: tires} = ctx
    stub_service("OPERATIONAL")
    {:ok, lv, _html} = problems(conn, team)
    ask(lv, tires)
    assert has_element?(lv, "dialog", "Mark “Tires: pressure and tread” fixed?")
    refute has_element?(lv, "dialog", "Mark fixed and return to service")
    refute has_element?(lv, "dialog", "Its other open problem")
  end

  test "a problem found after the confirm opened: the return changes nothing and asks again",
       ctx do
    %{conn: conn, team: team, truck: truck, weekly: weekly, cameron: cameron, tires: tires} = ctx
    stub_service("UNSERVICEABLE")
    {:ok, lv, _html} = problems(conn, team)
    ask(lv, tires)

    check_fixture(truck, weekly, cameron, %{
      answers: %{"Wipers and washer fluid" => {:problem, "Blade torn"}}
    })

    answer(lv, "return")
    refute_received {:records, "PATCH", _path, _body}
    refute Repo.reload!(tires).closed_at
    assert has_element?(lv, "dialog", "A problem was found on Truck 1 after you opened this.")
    assert has_element?(lv, "dialog", "“Wipers and washer fluid”")
  end

  test "a problem closed since the page drew changes nothing", ctx do
    %{conn: conn, team: team, tires: tires} = ctx
    stub_service("UNSERVICEABLE")
    {:ok, lv, _html} = problems(conn, team)

    tires
    |> Ecto.Changeset.change(closed_at: DateTime.utc_now(), closed_as: :fixed)
    |> Repo.update!()

    ask(lv, tires)
    assert has_element?(lv, "#flash-error", "This problem is already closed.")
  end

  describe "the item's status is the one record (R32)" do
    setup ctx do
      %{team: team, truck: truck, check: check} = ctx

      change_set =
        ChangeSet.propose!(%ChangeSet{team_id: team.id, source: :checks}, [
          %ChangeSetRow{
            action: :update_equipment_item,
            d4h_record_id: 30,
            old_value: %{"status" => "operational"},
            new_value: %{"status" => "unserviceable"}
          }
        ])

      [row] = change_set.rows
      row = ChangeSetRow.record!(row, {:applied, 30}, ~U[2026-12-14 18:01:00.000000Z])
      check |> Ecto.Changeset.change(change_set_row_id: row.id) |> Repo.update!()
      truck = truck |> Ecto.Changeset.change(status: "unserviceable") |> Repo.update!()
      %{truck: truck}
    end

    defp copied(truck, status),
      do: truck |> Ecto.Changeset.change(status: status) |> Repo.update!()

    defp shows(ctx) do
      %{conn: conn, team: team, truck: truck, tires: tires, lights: lights} = ctx
      {:ok, lv, _html} = problems(conn, team)
      {:ok, item, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}")
      {:ok, home, _html} = live(conn, ~p"/teams/#{team}")

      %{
        badges:
          Enum.count(
            [tires, lights],
            &has_element?(lv, "#problem-#{&1.id} .badge", "Unserviceable")
          ),
        hint: has_element?(item, "#item-status-hint"),
        hint_text: item |> element("#item-details") |> render(),
        level:
          cond do
            has_element?(home, "#attention-equipment_problems.is-danger") -> :danger
            has_element?(home, "#attention-equipment_problems.is-warning") -> :warning
          end
      }
    end

    test "badges, the hint, and the red follow the copy, and the problems stay open", ctx do
      assert %{badges: 2, hint: true, level: :danger} = shown = shows(ctx)
      assert shown.hint_text =~ "Since Cameron Ruiz&#39;s Weekly truck check on Dec 14"

      in_service = copied(ctx.truck, "operational")
      assert %{badges: 0, hint: false, level: :warning} = shows(ctx)
      assert length(EquipmentProblem.open_for_item(in_service)) == 2

      Repo.insert!(%D4HChange{
        team_id: ctx.team.id,
        equipment_item_id: ctx.truck.id,
        record_kind: :equipment_item,
        action: :changed,
        d4h_record_id: 30,
        label: "Truck 1",
        fields: ["status"],
        old_value: %{"status" => "operational"},
        new_value: %{"status" => "unserviceable"},
        seen_at: DateTime.utc_now()
      })

      copied(in_service, "unserviceable")
      assert %{badges: 2, hint: false, level: :danger} = shows(ctx)
    end
  end
end
