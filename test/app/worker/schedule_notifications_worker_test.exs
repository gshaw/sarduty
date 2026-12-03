defmodule App.Worker.ScheduleNotificationsWorkerTest do
  use ExUnit.Case, async: true

  alias App.Model.Team
  alias App.Worker.ScheduleNotificationsWorker

  # Toronto, not Vancouver: BC keeps one clock from Nov 2026, so its zone has no changes.
  @toronto %Team{
    id: 1,
    timezone: "America/Toronto",
    member_logins: true,
    chores_enabled: true,
    certificates_enabled: true
  }

  @saved MapSet.new([{1, :chores}, {1, :certificates}, {2, :chores}])

  defp plan(teams, now, saved \\ @saved),
    do: ScheduleNotificationsWorker.plan(teams, saved, now)

  test "nothing before 07:00 on the team's clock" do
    # 06:59 in Toronto, EST.
    assert plan([@toronto], ~U[2026-12-02 11:59:00Z]) == []
  end

  test "at 07:00 and at 09:00 the same dispatch for the same day and window" do
    at_seven = plan([@toronto], ~U[2026-12-02 12:00:00Z])
    at_nine = plan([@toronto], ~U[2026-12-02 14:00:00Z])

    assert at_seven == at_nine

    assert Enum.sort_by(at_seven, & &1.kind) == [
             %{
               team_id: 1,
               kind: :certificates,
               day: ~D[2026-12-02],
               start: ~U[2026-12-01 12:00:00.000000Z],
               finish: ~U[2026-12-02 12:00:00.000000Z]
             },
             %{
               team_id: 1,
               kind: :chores,
               day: ~D[2026-12-02],
               start: ~U[2026-12-01 12:00:00.000000Z],
               finish: ~U[2026-12-02 12:00:00.000000Z]
             }
           ]
  end

  test "a team on a half-hour zone gets its first at 07:30" do
    team = %{@toronto | id: 2, timezone: "America/St_Johns"}

    # 06:30 and 07:30 in St. John's, NST (UTC-3:30).
    assert plan([team], ~U[2026-12-02 10:00:00Z]) == []
    assert [%{day: ~D[2026-12-02], kind: :chores}] = plan([team], ~U[2026-12-02 11:00:00Z])
  end

  test "a team with the feature off, or Nobody saved, gets none" do
    off = %{@toronto | chores_enabled: false, certificates_enabled: false}
    assert plan([off], ~U[2026-12-02 14:00:00Z]) == []
    assert plan([@toronto], ~U[2026-12-02 14:00:00Z], MapSet.new()) == []
  end

  test "late in the day still plans that day, until midnight on the team's clock" do
    # 23:30 on Dec 2 in Toronto.
    assert [%{day: ~D[2026-12-02]} | _] = plan([@toronto], ~U[2026-12-03 04:30:00Z])
  end

  test "the window is right on a day the clock changes" do
    # Clocks went back on Nov 1, 2026 in Toronto: 07:00 EDT on Oct 31, 07:00 EST on Nov 1.
    assert ScheduleNotificationsWorker.window(~D[2026-11-01], "America/Toronto") ==
             {~U[2026-10-31 11:00:00.000000Z], ~U[2026-11-01 12:00:00.000000Z]}

    # Clocks went forward on Mar 8, 2026: 23 hours.
    assert ScheduleNotificationsWorker.window(~D[2026-03-08], "America/Toronto") ==
             {~U[2026-03-07 12:00:00.000000Z], ~U[2026-03-08 11:00:00.000000Z]}
  end
end
