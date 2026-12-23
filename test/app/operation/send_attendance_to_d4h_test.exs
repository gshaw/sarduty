defmodule App.Operation.SendAttendanceToD4HTest do
  use ExUnit.Case, async: true

  alias App.Accounts.User
  alias App.Adapter.D4H.AttendanceInfo
  alias App.Model.Activity
  alias App.Model.Member
  alias App.Model.Team
  alias App.Operation.SendAttendanceToD4H

  @start ~U[2026-10-10 16:00:00Z]
  @finish ~U[2026-10-10 22:00:00Z]

  defp member(id, name), do: %Member{id: id, d4h_member_id: 1000 + id, name: name}

  defp time(member, notes \\ []),
    do: %{member: member, arrived_at: @start, left_at: @finish, notes: notes}

  defp row(member, status, attrs \\ []) do
    struct(
      %AttendanceInfo{
        d4h_attendance_id: 5000 + member.id,
        d4h_member_id: member.d4h_member_id,
        status: status,
        started_at: @start,
        finished_at: @finish
      },
      attrs
    )
  end

  defp plan(times, rows, members) do
    times
    |> SendAttendanceToD4H.plan(rows, members)
    |> Map.new(&{&1.member.name, &1})
  end

  test "a member who signed up and arrived is marked attending with the door's times" do
    mei = member(1, "Mei")
    late = %{time(mei) | arrived_at: ~U[2026-10-10 16:20:00Z]}

    %{"Mei" => change} = plan([late], [row(mei, "requested")], [mei])

    assert change.action == :update
    assert change.d4h_attendance_id == 5001
    assert change.arrived_at == ~U[2026-10-10 16:20:00Z]
    assert change.selected
  end

  test "a time outside the activity's days starts unchecked, and can still be sent" do
    [mei, lena] = [member(1, "Mei"), member(2, "Lena")]
    times = [time(mei, [:outside_days]), time(lena, [:outside_days])]
    changes = plan(times, [row(mei, "absent")], [mei, lena])

    assert %{"Mei" => %{action: :update, selected: false}} = changes
    assert %{"Lena" => %{action: :create, selected: false}} = changes
    assert changes |> Map.values() |> Enum.all?(&SendAttendanceToD4H.sendable?/1)
  end

  test "a member changed by hand is left out, so the review never undoes it (#766)" do
    [mei, riley] = [member(1, "Mei"), member(2, "Riley")]
    rows = [row(mei, "attending"), row(riley, "attending")]

    # Riley was marked attended on the Members tab, with no scan: never offered as absent.
    changes = SendAttendanceToD4H.plan([time(mei)], rows, [mei, riley], MapSet.new([riley.id]))
    assert Enum.map(changes, & &1.member.name) == ["Mei"]
  end

  test "left_out/2: changed by hand with no scan since" do
    changed_at = ~U[2026-10-10 18:00:00Z]
    changed = %{1 => changed_at, 2 => changed_at, 3 => changed_at}

    scans = [
      %{member_id: 2, scanned_at: ~U[2026-10-10 17:00:00Z]},
      %{member_id: 3, scanned_at: ~U[2026-10-10 17:00:00Z]},
      %{member_id: 3, scanned_at: ~U[2026-10-10 18:30:00Z]}
    ]

    # Member 3 scanned after the change, so the review offers their scans again.
    assert SendAttendanceToD4H.left_out(changed, scans) == MapSet.new([1, 2])
  end

  test "a member D4H has no row for is added, never updated" do
    lena = member(2, "Lena")

    assert %{"Lena" => %{action: :create, d4h_attendance_id: nil, selected: true}} =
             plan([time(lena)], [], [lena])
  end

  test "a member who signed up and didn't arrive is marked absent, a no-show" do
    [mei, sam] = [member(1, "Mei"), member(3, "Sam")]

    assert %{"Sam" => %{action: :absent, selected: true} = change} =
             plan([time(mei)], [row(sam, "attending")], [mei, sam])

    assert change.notes == [:signed_up_without_scan]
    assert SendAttendanceToD4H.no_show?(change)
  end

  test "with no scans the door wasn't used, so nobody is marked absent" do
    sam = member(3, "Sam")
    assert plan([], [row(sam, "attending")], [sam]) == %{}
  end

  test "a member who never replied and didn't arrive is marked absent, not a no-show" do
    [mei, jo] = [member(1, "Mei"), member(4, "Jo")]

    assert %{"Jo" => %{action: :absent, selected: true} = change} =
             plan([time(mei)], [row(jo, "requested")], [mei, jo])

    assert change.notes == [:no_reply_without_scan]
    refute SendAttendanceToD4H.no_show?(change)

    assert %{reason: "No reply, did not arrive", new_value: %{"status" => "ABSENT"}} =
             SendAttendanceToD4H.change_set_row(%Activity{}, change)
  end

  test "with no scans nobody who never replied is marked absent" do
    jo = member(4, "Jo")
    assert plan([], [row(jo, "requested")], [jo]) == %{}
  end

  test "an absent row with no scan is left alone" do
    [mei, alex] = [member(1, "Mei"), member(5, "Alex")]
    changes = plan([time(mei)], [row(alex, "absent")], [mei, alex])
    assert Map.keys(changes) == ["Mei"]
  end

  test "attending with the same times already is no change" do
    mei = member(1, "Mei")

    assert %{"Mei" => %{action: :unchanged, selected: false}} =
             plan([time(mei)], [row(mei, "attending")], [mei])
  end

  test "times that need fixing can't be sent" do
    mei = member(1, "Mei")

    assert %{"Mei" => %{action: :blocked} = change} =
             plan([time(mei, [:left_before_arriving])], [row(mei, "requested")], [mei])

    refute SendAttendanceToD4H.sendable?(change)
  end

  test "a D4H row for someone not on the team is skipped" do
    [mei, stranger] = [member(1, "Mei"), member(9, "Stranger")]
    changes = plan([time(mei)], [row(stranger, "attending")], [mei])
    assert Map.keys(changes) == ["Mei"]
  end

  test "a member with two D4H rows gets one change, on the first row" do
    mei = member(1, "Mei")
    rows = [row(mei, "requested"), row(mei, "requested", d4h_attendance_id: 9999)]

    assert [%{action: :update, d4h_attendance_id: 5001}] =
             SendAttendanceToD4H.plan([time(mei)], rows, [mei])
  end

  # Up to date, a review counts the attendance as sent (#475).
  test "a plan is up to date when every change is no change" do
    [mei, sam] = [member(1, "Mei"), member(2, "Sam")]

    assert [time(mei)]
           |> SendAttendanceToD4H.plan([row(mei, "attending")], [mei])
           |> SendAttendanceToD4H.up_to_date?()

    refute [time(mei)]
           |> SendAttendanceToD4H.plan([row(mei, "attending"), row(sam, "attending")], [mei, sam])
           |> SendAttendanceToD4H.up_to_date?()

    refute [time(mei, [:left_before_arriving])]
           |> SendAttendanceToD4H.plan([row(mei, "attending")], [mei])
           |> SendAttendanceToD4H.up_to_date?()
  end

  test "a send finishes its review when every change sent went through and none waits" do
    [mei, sam] = [member(1, "Mei"), member(2, "Sam")]
    [update] = SendAttendanceToD4H.plan([time(mei)], [row(mei, "requested")], [mei])

    assert SendAttendanceToD4H.finished?([update], [{update, :ok}])
    refute SendAttendanceToD4H.finished?([update], [{update, {:error, "Not allowed"}}])

    with_blocked =
      SendAttendanceToD4H.plan(
        [time(mei), time(sam, [:left_before_arriving])],
        [row(mei, "requested")],
        [mei, sam]
      )

    refute SendAttendanceToD4H.finished?(with_blocked, [{update, :ok}])
  end

  test "refuses an activity deleted in D4H before reading D4H" do
    team = %Team{id: 1, d4h_access_key: "key"}
    activity = %Activity{team_id: 1, deleted_at: ~U[2026-10-05 06:00:00Z]}

    assert SendAttendanceToD4H.preview(team, activity) == {:error, :deleted}

    assert SendAttendanceToD4H.call(team, activity, %User{}, [], @start, @start) ==
             {:error, :deleted}
  end
end
