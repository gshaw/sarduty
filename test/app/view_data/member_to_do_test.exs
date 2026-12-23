defmodule App.ViewData.MemberToDoTest do
  use ExUnit.Case, async: true

  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias App.ViewData.MemberToDo

  @card %{id: 1}

  defp row(status, title, days_left),
    do: %{status: status, award: %{qualification: %{title: title}}, days_left: days_left}

  defp keys(items), do: Enum.map(items, & &1.key)

  test "checks due: one line a checklist, soonest first (#407)" do
    aed = %{id: 1, name: "AED monthly"}
    radios = %{id: 2, name: "Radio batteries"}

    radio = fn n ->
      %{checklist: radios, item: %{id: n, title: "Radio #{n}"}, due: ~D[2026-12-10]}
    end

    due = [
      radio.(1),
      %{checklist: aed, item: %{id: 9, title: "AED"}, due: ~D[2026-12-14]},
      radio.(2),
      radio.(3),
      radio.(4)
    ]

    assert [%{key: :check, checklist: ^radios, items: items}, %{checklist: ^aed, items: [_aed]}] =
             MemberToDo.items(nil, false, [], checks: due)

    assert length(items) == 4
  end

  describe "off call (#1267)" do
    # Tuesday, Dec 22, 2026, 10:00 on the team's clock.
    @now ~U[2026-12-22 17:00:00Z]

    defp off_call_items(times, periods \\ [], member \\ %{}) do
      team = %Team{timezone: "America/Vancouver", d4h_on_call: true, on_call_enabled: true}
      member = struct!(%Member{id: 1, starts_off_call: false}, member)
      on_call = OnCall.of(team, member, times, periods, @now)
      MemberToDo.items(@card, false, [], on_call: on_call, sign: [%{id: 5}])
    end

    defp once(attrs \\ %{}) do
      hours = %{starts_at: ~U[2026-12-22 16:00:00Z], ends_at: ~U[2026-12-28 01:00:00Z]}
      struct!(%OffCallTime{id: 1, type: :off}, Map.merge(hours, attrs))
    end

    defp away, do: %MemberAwayPeriod{starts_on: ~D[2026-12-20], ends_on: ~D[2027-01-11]}

    test "a time entered once that covers now is first, until it ends" do
      assert [%{key: :off_call, on_call: on_call}, %{key: :sign}, %{key: :card}] =
               off_call_items([once()])

      assert on_call.until == ~U[2026-12-28 01:00:00Z]
      assert OnCall.can_end?(on_call)

      coming = once(%{starts_at: ~U[2026-12-22 17:00:01Z]})
      over = once(%{ends_at: @now})
      assert keys(off_call_items([coming, over])) == [:sign, :card]
    end

    test "not for a weekly time, a D4H repeat, or an away period" do
      weekly = %OffCallTime{
        id: 2,
        type: :off,
        days: [2],
        start_time: ~T[07:00:00],
        finish_time: ~T[16:00:00],
        last_on: ~D[2027-03-26]
      }

      for {times, periods} <- [{[weekly], []}, {[once(%{d4h_repeat_id: 7})], []}, {[], [away()]}],
          do: assert(keys(off_call_items(times, periods)) == [:sign, :card])

      # Nor for a member D4H starts off call, or on a team with On call off.
      assert keys(off_call_items([once()], [], %{starts_off_call: true})) == [:sign, :card]
      assert keys(MemberToDo.items(@card, false, [], on_call: nil)) == [:card]
    end

    test "while they are away too, there is nothing for them to end" do
      assert [%{key: :off_call, on_call: on_call} | _] = off_call_items([once()], [away()])
      refute OnCall.can_end?(on_call)
      assert on_call.until == ~D[2027-01-11]
    end
  end

  test "the card stays until it's in Wallet, and a member with no card has no item" do
    assert keys(MemberToDo.items(@card, false, [])) == [:card]
    assert MemberToDo.items(@card, true, []) == []
    assert MemberToDo.items(nil, false, []) == []
  end

  test "each qualification expiring within 60 days, with its days left" do
    rows = [
      row(:expiring, "First Aid", 41),
      row(:expiring, "Radio", 1),
      row(:current, "Swiftwater", 132),
      row(:expired, "Rope", -750)
    ]

    assert [%{days: 41}, %{days: 1}] = MemberToDo.items(nil, false, rows)
  end

  test "a declined photo is one item, and none without one (#1029)" do
    photo = %{id: 3, decline_message: nil}

    assert [%{key: :declined_photo, photo: ^photo}] =
             MemberToDo.items(nil, false, [], declined_photo: photo)

    assert MemberToDo.items(nil, false, [], declined_photo: nil) == []

    # An ask for a photo (#1030) shows alone, and an unanswered decline takes its place,
    # whether the decline made the ask or a team admin asked again after it.
    asked = %{ask: %App.Model.PhotoAsk{id: 1}, asked_by: "Alex Chen"}

    assert [%{key: :photo_ask, asked_by: "Alex Chen"}] =
             MemberToDo.items(nil, false, [], photo_ask: asked)

    assert [%{key: :declined_photo}] =
             MemberToDo.items(nil, false, [], declined_photo: photo, photo_ask: asked)

    assert MemberToDo.items(nil, false, [], photo_ask: nil) == []

    by_decline = %{asked | ask: %App.Model.PhotoAsk{id: 1, declined: true}}

    assert [%{key: :declined_photo}] =
             MemberToDo.items(nil, false, [], declined_photo: photo, photo_ask: by_decline)
  end

  test "Add your photo shows with no photo, unless an ask or a decline says it (#1028)" do
    assert [%{key: :add_photo}] = MemberToDo.items(nil, false, [], no_photo?: true)
    assert MemberToDo.items(nil, false, [], no_photo?: false) == []

    asked = %{ask: %App.Model.PhotoAsk{id: 1}, asked_by: "Alex Chen"}

    assert [%{key: :photo_ask}] =
             MemberToDo.items(nil, false, [], no_photo?: true, photo_ask: asked)

    assert [%{key: :declined_photo}] =
             MemberToDo.items(nil, false, [], no_photo?: true, declined_photo: %{id: 3})
  end

  test "items come card, then qualifications" do
    rows = [row(:expiring, "First Aid", 41)]
    items = MemberToDo.items(@card, false, rows)
    assert keys(items) == [:card, :qualification]
  end

  test "declined chores are one item until the member deletes them" do
    chores = [
      %{status: :declined, id: 1},
      %{status: :accepted, id: 2},
      %{status: :declined, id: 3}
    ]

    assert [%{key: :declined_chores, chores: [%{id: 1}, %{id: 3}]}] =
             MemberToDo.items(nil, false, [], chores: chores)

    assert MemberToDo.items(nil, false, [], chores: [%{status: :waiting, id: 4}]) ==
             []
  end

  test "declined safety reports are one item until the member deletes them (#841)" do
    reports = [%{status: :declined, id: 1}, %{status: :waiting, id: 2}]

    assert [%{key: :declined_safety_reports, safety_reports: [%{id: 1}]}] =
             MemberToDo.items(nil, false, [], safety_reports: reports)

    assert MemberToDo.items(nil, false, [], safety_reports: [%{status: :accepted, id: 3}]) == []
  end

  test "a waiting certificate takes its qualification off; a declined one is an item (#493)" do
    rows = [
      %{status: :expiring, award: %{qualification_id: 7}, days_left: 19},
      %{status: :expiring, award: %{qualification_id: 8}, days_left: 30}
    ]

    certificates = [
      %{status: :waiting, qualification_id: 7, id: 1},
      %{status: :declined, qualification_id: 8, id: 2}
    ]

    assert [%{key: :qualification, award: %{qualification_id: 8}}, item] =
             MemberToDo.items(nil, false, rows, certificates: certificates)

    assert %{key: :declined_certificates, certificates: [%{id: 2}]} = item
  end
end
