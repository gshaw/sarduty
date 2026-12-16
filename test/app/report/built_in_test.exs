defmodule App.Report.BuiltInTest do
  # The questions Members stopped asking as filters (#784 feedback): each a built-in report.
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.Member
  alias App.Model.MemberCard
  alias App.Report
  alias App.Report.BuiltIn
  alias App.Report.Photo
  alias App.ViewData.Reports

  @now ~U[2026-06-15 19:00:00Z]

  defp rows(team, slug, params \\ %{}) do
    {:ok, view} = Report.page(BuiltIn.get(slug).query, team, params, @now)
    view.result.rows
  end

  defp ids(team, slug, params \\ %{}),
    do: team |> rows(slug, params) |> Enum.map(&hd/1) |> MapSet.new()

  # A team with a Retiring group, and `member` in it.
  defp retiring(team, member) do
    leavers = group_fixture(team, %{title: "Leavers"})
    group_member_fixture(leavers, member)

    team
    |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id)
    |> App.Repo.update!()
  end

  test "Hours in a tag counts only the activities with the tag, on this team" do
    team = team_fixture()
    tag_fixture(team, "Rope Rescue")
    rope = activity_fixture(team, %{started_at: ~U[2026-03-01 18:00:00Z], tags: ["Rope Rescue"]})

    other =
      activity_fixture(team, %{started_at: ~U[2026-03-08 18:00:00Z], tags: ["Primary Hours"]})

    avery = member_fixture(team, %{name: "Avery Rope", joined_at: ~U[2020-01-01 00:00:00Z]})
    blake = member_fixture(team, %{name: "Blake Ground", joined_at: ~U[2020-01-01 00:00:00Z]})

    attendance_fixture(rope, avery, %{
      duration_in_minutes: 180,
      finished_at: DateTime.add(rope.started_at, 180 * 60)
    })

    attendance_fixture(other, avery, %{
      duration_in_minutes: 60,
      finished_at: DateTime.add(other.started_at, 60 * 60)
    })

    attendance_fixture(other, blake, %{
      duration_in_minutes: 60,
      finished_at: DateTime.add(other.started_at, 60 * 60)
    })

    # Another team's activity with the same tag counts for nothing here.
    other_team = team_fixture()

    attendance_fixture(
      activity_fixture(other_team, %{tags: ["Rope Rescue"]}),
      member_fixture(other_team)
    )

    rows = rows(team, "hours-in-a-tag", %{"tag" => "Rope Rescue"})
    assert [avery.id, 1, 180] in rows
    assert [blake.id, 0, 0] in rows
  end

  test "Members missing details names what each lacks, for current members" do
    team = team_fixture()
    no_phone = member_fixture(team, %{phone: nil})
    neither = member_fixture(team, %{phone: "", email: nil})
    no_address = member_fixture(team, %{address: ""})
    bounces = member_fixture(team, %{email: "bounces@example.com"})
    spam = member_fixture(team, %{email: "spam@example.com", address: nil})
    complete = member_fixture(team)
    retired = member_fixture(team, %{phone: nil, left_at: ~U[2025-01-01 00:00:00Z]})
    member_fixture(team_fixture(), %{phone: nil})
    Member.record_email_problem("bounces@example.com", :no_such_address)
    Member.record_email_problem("spam@example.com", :spam_report)

    missing =
      team |> rows("members-missing-details") |> Map.new(fn [id, _, text] -> {id, text} end)

    assert missing == %{
             no_phone.id => "Mobile phone",
             neither.id => "Mobile phone, Email",
             no_address.id => "Address",
             bounces.id => "Email (does not exist)",
             spam.id => "Email (marked as spam), Address"
           }

    refute Map.has_key?(missing, complete.id) or Map.has_key?(missing, retired.id)
  end

  test "Members holding items: who holds some, and, for Home's link, retiring members who hold none" do
    team = team_fixture()
    holding = member_fixture(team, %{name: "Holly Holding"})
    clear = member_fixture(team, %{name: "Clara Clear"})
    equipment_item_fixture(team, %{member_id: holding.id, status: "retired"})
    other_team = team_fixture()
    equipment_item_fixture(other_team, %{member_id: member_fixture(other_team).id})

    assert ids(team, "members-holding-items") == MapSet.new([holding.id])

    assert clear.id in ids(team, "members-holding-items", %{"items" => "none"})
    refute holding.id in ids(team, "members-holding-items", %{"items" => "none"})
  end

  test "Members holding items lists the retiring members who hold none, for Needs attention's link" do
    team = team_fixture()
    clear = member_fixture(team, %{name: "Clara Clear"})
    bot = member_fixture(team, %{name: "Pager", not_a_person: true})
    team = retiring(team, clear)
    params = %{"standing" => "retiring", "items" => "none"}

    assert ids(team, "members-holding-items", params) == MapSet.new([clear.id])
    refute bot.id in ids(team, "members-holding-items", %{"items" => "none"})
  end

  test "Members who can log in: who D4H lets log in, and who has No access" do
    team = team_fixture()
    can = member_fixture(team, %{name: "Cam Can", d4h_permission: 2})
    cannot = member_fixture(team, %{name: "Nell None", d4h_permission: 4})
    unknown = member_fixture(team, %{name: "Una Unknown", d4h_permission: nil})

    some = ids(team, "members-who-can-log-in")
    assert can.id in some
    refute cannot.id in some or unknown.id in some

    none = ids(team, "members-who-can-log-in", %{"access" => "none"})
    assert cannot.id in none
    refute can.id in none or unknown.id in none
  end

  test "Members who can log in lists the retiring members D4H still lets in, for Needs attention's link" do
    team = team_fixture()
    can = member_fixture(team, %{name: "Cam Can", d4h_permission: 2})
    bot = member_fixture(team, %{name: "Pager", not_a_person: true, d4h_permission: 2})
    team = retiring(team, can)
    params = %{"standing" => "retiring", "access" => "some"}

    assert ids(team, "members-who-can-log-in", params) == MapSet.new([can.id])
    refute bot.id in ids(team, "members-who-can-log-in")
  end

  test "Members without a photo lists current members, with a card already out too (#1012)" do
    team = team_fixture()
    waiting = member_fixture(team, %{has_photo: false})
    carded = member_fixture(team, %{has_photo: false})
    card = member_card_fixture(carded)
    member_fixture(team)
    member_fixture(team, %{has_photo: false, left_at: ~U[2020-01-01 00:00:00Z]})
    member_fixture(team, %{has_photo: false, not_a_person: true})

    rows = rows(team, "members-without-a-photo")
    assert rows |> Enum.map(&hd/1) |> MapSet.new() == MapSet.new([waiting.id, carded.id])
    assert [carded.id, carded.position, MemberCard.format_code(card.code)] in rows
  end

  test "only a team with ID cards runs Members without a photo" do
    report = BuiltIn.get("members-without-a-photo")
    assert BuiltIn.runs?(report, team_fixture())
    off = team_fixture(%{id_cards_enabled: false})
    refute BuiltIn.runs?(report, off)
    refute report in BuiltIn.for_team(off)
    assert Reports.find(off, report.slug, @now) == nil
  end

  test "Members with a photo waiting lists current, counted members, linked to their ID card" do
    team = team_fixture(%{member_photos_enabled: true})
    waiting = member_fixture(team, %{has_photo: false})
    member_photo_fixture(waiting)
    replacing = member_fixture(team)
    member_photo_fixture(replacing)
    member_photo_fixture(member_fixture(team), %{status: :accepted})
    member_photo_fixture(member_fixture(team, %{left_at: ~U[2020-01-01 00:00:00Z]}))
    member_photo_fixture(member_fixture(team, %{not_a_person: true}))
    member_photo_fixture(member_fixture(team_fixture(%{member_photos_enabled: true})))

    assert ids(team, "members-with-a-photo-waiting") == MapSet.new([waiting.id, replacing.id])

    {:ok, view} = Report.page(BuiltIn.get("members-with-a-photo-waiting").query, team, %{}, @now)
    assert hd(view.result.columns).format == "card"
  end

  test "only a team with Member photos runs Members with a photo waiting" do
    report = BuiltIn.get("members-with-a-photo-waiting")
    assert BuiltIn.runs?(report, team_fixture(%{member_photos_enabled: true}))
    off = team_fixture()
    refute BuiltIn.runs?(report, off)
    refute report in BuiltIn.for_team(off)
  end

  test "Member photos lists every current, counted member A to Z as a grid of photos (#1177)" do
    team = team_fixture()
    zoe = member_fixture(team, %{name: "Zoe Park"})
    avery = member_fixture(team, %{name: "Avery Chen", has_photo: false})
    member_photo_fixture(avery)
    member_fixture(team, %{name: "Ben Old", left_at: ~U[2020-01-01 00:00:00Z]})
    member_fixture(team, %{name: "Truck 1", not_a_person: true})

    {:ok, view} = Report.page(BuiltIn.get("member-photos").query, team, %{}, @now)
    assert view.chart.kind == :photos

    assert [
             [%Photo{member_id: avery_id, version: nil}, avery_id, _],
             [%Photo{member_id: zoe_id, version: 0}, zoe_id, _]
           ] = view.result.rows

    assert {avery_id, zoe_id} == {avery.id, zoe.id}
  end

  test "Member photos runs on a team with ID cards or Member photos (#1177)" do
    report = BuiltIn.get("member-photos")
    assert BuiltIn.runs?(report, team_fixture())

    assert BuiltIn.runs?(
             report,
             team_fixture(%{id_cards_enabled: false, member_photos_enabled: true})
           )

    off = team_fixture(%{id_cards_enabled: false})
    refute BuiltIn.runs?(report, off)
    refute report in BuiltIn.for_team(off)
  end

  test "Activities missing required fields keeps the past ones with a required field empty" do
    team = team_fixture()
    custom_field_fixture(team, %{d4h_custom_field_id: 454, required: true})
    past = %{activity_kind: "incident", started_at: ~U[2026-05-01 18:00:00Z]}
    missing = activity_fixture(team, Map.merge(past, %{custom_values: %{}}))
    activity_fixture(team, Map.merge(past, %{custom_values: %{"454" => "1"}}))

    activity_fixture(team, %{
      activity_kind: "incident",
      custom_values: %{},
      started_at: ~U[2026-07-01 18:00:00Z]
    })

    assert ids(team, "activities-missing-required-fields") == MapSet.new([missing.id])
  end

  describe "checks, for a team with Checklists (#1241)" do
    setup do
      team = team_fixture(%{checklists_enabled: true})
      truck = equipment_item_fixture(team, %{title: "Truck 1"})
      member = member_fixture(team, %{name: "Cameron Ruiz"})
      lines = "Tires\nLights\nSeat belts"
      pre_trip = checklist_fixture(team, %{name: "Truck pre-trip", items: [truck], lines: lines})
      weekly = checklist_fixture(team, %{name: "Weekly", items: [truck], lines: lines})
      %{team: team, truck: truck, member: member, pre_trip: pre_trip, weekly: weekly}
    end

    defp check_on(ctx, checklist, at, answers \\ %{}),
      do: check_fixture(ctx.truck, ctx[checklist], ctx.member, %{at: at, answers: answers})

    defp dates(team, params \\ %{}),
      do: team |> rows("checks-done", params) |> Enum.map(&(&1 |> hd() |> DateTime.to_date()))

    test "Checks done is the last 90 days, newest first, and its menus and sorts work", ctx do
      %{team: team} = ctx
      check_on(ctx, :pre_trip, ~U[2026-02-01 18:00:00.000000Z])
      check_on(ctx, :pre_trip, ~U[2026-05-10 18:00:00.000000Z], %{"Tires" => {:skip, nil}})
      two = %{"Tires" => {:problem, "Flat."}, "Lights" => {:problem, "Out."}}
      check_on(ctx, :weekly, ~U[2026-06-01 18:00:00.000000Z], two)
      check_on(ctx, :pre_trip, ~U[2026-06-10 18:00:00.000000Z])

      assert dates(team) == [~D[2026-06-10], ~D[2026-06-01], ~D[2026-05-10]]
      assert length(dates(team, %{"when" => "365d"})) == 4
      assert dates(team, %{"found" => "problems"}) == [~D[2026-06-01]]
      assert dates(team, %{"found" => "none"}) == [~D[2026-06-10], ~D[2026-05-10]]
      assert dates(team, %{"checklist" => "Weekly"}) == [~D[2026-06-01]]
      assert hd(dates(team, %{"sort" => "date-"})) == ~D[2026-05-10]
      assert hd(dates(team, %{"sort" => "problems"})) == ~D[2026-06-01]
      assert hd(dates(team, %{"sort" => "skipped"})) == ~D[2026-05-10]

      {:ok, view} = Report.page(BuiltIn.get("checks-done").query, team, %{}, @now)
      checklist = Enum.find(view.filters, &(&1.name == "checklist"))
      assert Enum.map(checklist.options, &elem(&1, 0)) == ["All", "Truck pre-trip", "Weekly"]
    end

    test "Check log keeps each check's lines together, in order", ctx do
      at = ~U[2026-06-01 18:00:00.000000Z]
      check_on(ctx, :pre_trip, at)
      check_on(ctx, :weekly, at)
      check_on(ctx, :weekly, DateTime.add(at, 1, :day))

      assert ctx.team |> rows("check-log") |> Enum.map(&{Enum.at(&1, 2), Enum.at(&1, 3)}) ==
               for(
                 checklist <- ["Weekly", "Truck pre-trip", "Weekly"],
                 line <- ["Tires", "Lights", "Seat belts"],
                 do: {checklist, line}
               )
    end

    test "Check log's Item menu tells apart two items with one title", ctx do
      %{team: team, truck: truck, member: member} = ctx
      twin = equipment_item_fixture(team, %{title: "Truck 1"})
      at = ~U[2026-06-01 18:00:00.000000Z]
      check_on(ctx, :weekly, at, %{"Lights" => {:problem, "Out."}})
      check_fixture(twin, ctx.pre_trip, member, %{at: at})

      query = BuiltIn.get("check-log").query
      {:ok, view} = Report.page(query, team, %{"item" => "#{twin.id}"}, @now)
      item = Enum.find(view.filters, &(&1.name == "item"))

      assert Enum.sort(item.options) ==
               Enum.sort([
                 {"All", "all"},
                 {"Truck 1", "#{truck.id}"},
                 {"Truck 1", "#{twin.id}"}
               ])

      assert item.combobox
      assert view.total == 3
      assert view.result.rows |> Enum.map(&Enum.at(&1, 1)) |> Enum.uniq() == [twin.id]

      assert [[_, _, _, "Lights", "problem", "Out.", _]] =
               rows(team, "check-log", %{"answer" => "problem"})
    end

    test "Check problems lists open and closed, newest first, 50 a page", ctx do
      %{team: team, truck: truck} = ctx
      old = ~U[2026-06-01 18:00:00.000000Z]
      check_on(ctx, :pre_trip, old, %{"Tires" => {:problem, "Flat."}})

      App.Repo.update_all(App.Model.EquipmentProblem,
        set: [closed_at: DateTime.add(old, 2, :day), closed_as: :fixed]
      )

      check_on(ctx, :pre_trip, ~U[2026-06-13 18:00:00.000000Z], %{"Lights" => {:problem, "Out."}})

      {:ok, view} = Report.page(BuiltIn.get("check-problems").query, team, %{}, @now)

      assert Enum.map(view.result.columns, & &1.label) ==
               ["Item", "Problem", "Note", "Opened", "Closed", "Closed as", "Days open"]

      assert [
               [truck_id, "Lights", "Out.", _, nil, nil, 2],
               [truck_id, "Tires", "Flat.", _, ~U[2026-06-03 18:00:00Z], "fixed", 2]
             ] = view.result.rows

      assert truck_id == truck.id
      assert {view.page.page_size, view.filters} == {50, []}
    end
  end
end
