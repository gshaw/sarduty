defmodule App.Worker.SendNotificationWorkerTest do
  use App.DataCase
  use Oban.Testing, repo: App.Repo, engine: Oban.Engines.Lite

  import App.DataFixtures

  alias App.Operation.SaveTeamNotification
  alias App.Worker.DispatchNotificationWorker
  alias App.Worker.ScheduleNotificationsWorker
  alias App.Worker.SendNotificationWorker

  setup do
    team = member_logins_team_fixture()
    day = Service.Period.today(DateTime.utc_now(), team.timezone)
    {start, finish} = ScheduleNotificationsWorker.window(day, team.timezone)

    %{
      team: team,
      category: chore_category_fixture(team),
      day: day,
      start: start,
      finish: finish,
      afternoon: DateTime.add(start, 8, :hour)
    }
  end

  defp args(c, kind, day \\ nil) do
    %{
      team_id: c.team.id,
      kind: kind,
      day: day || c.day,
      start: c.start,
      finish: c.finish
    }
  end

  defp dispatch(c, kind, opts \\ []) do
    perform_job(DispatchNotificationWorker, args(c, kind, opts[:day]),
      attempt: Keyword.get(opts, :attempt, 1)
    )
  end

  defp chore(c, member, attrs \\ %{}),
    do: chore_fixture(member, c.category, Map.merge(%{inserted_at: c.afternoon}, attrs))

  defp emails do
    receive do
      {:email, email} -> [email | emails()]
    after
      0 -> []
    end
  end

  defp to(email), do: email.to |> hd() |> elem(1)

  defp listed(email),
    do: email.text_body |> String.split("\n") |> Enum.filter(&String.starts_with?(&1, "- "))

  test "each pick gets one email, without what they logged or was logged with theirs", c do
    pick_a = logged_in_manager_fixture(c.team, %{name: "Alex Chen"})
    pick_b = logged_in_manager_fixture(c.team, %{name: "Blake Morrison"})
    {:ok, _team} = SaveTeamNotification.save(c.team, :chores, :picked, [pick_a.id, pick_b.id])

    riley = member_fixture(c.team, %{name: "Riley Okafor"})
    sam = member_fixture(c.team, %{name: "Sam Rivera"})
    taylor = member_fixture(c.team, %{name: "Taylor Kim"})

    chore(c, riley, %{logged_by_member_id: riley.id})
    chore(c, riley, %{logged_by_member_id: riley.id})
    chore(c, sam, %{logged_by_member_id: pick_a.id})
    together = Ecto.UUID.generate()
    chore(c, taylor, %{logged_by_member_id: taylor.id, logged_together_id: together})
    chore(c, pick_b, %{logged_by_member_id: taylor.id, logged_together_id: together})
    chore(c, riley, %{inserted_at: DateTime.add(c.start, -1, :hour)})
    chore(c, riley, %{status: :accepted})

    assert dispatch(c, :chores) == :ok

    by_to = Map.new(emails(), &{to(&1), &1})
    assert map_size(by_to) == 2

    a = by_to[pick_a.email]
    assert a.subject == "#{c.team.name}: 4 chores to accept"

    assert a |> listed() |> Enum.map(&(&1 |> String.split(",") |> hd())) ==
             ["- Blake Morrison", "- Riley Okafor", "- Riley Okafor", "- Taylor Kim"]

    b = by_to[pick_b.email]
    assert b.subject == "#{c.team.name}: 3 chores to accept"

    assert b |> listed() |> Enum.map(&(&1 |> String.split(",") |> hd())) ==
             ["- Riley Okafor", "- Riley Okafor", "- Sam Rivera"]

    assert dispatch(c, :certificates) == :ok
    assert emails() == []
  end

  test "someone whose only items are their own gets none, as the only team admin too", c do
    alex = logged_in_manager_fixture(c.team, %{name: "Alex Chen"})
    {:ok, _team} = SaveTeamNotification.save(c.team, :chores, :every, [])

    assert dispatch(c, :chores) == :ok
    assert emails() == []

    chore(c, alex, %{logged_by_member_id: alex.id})
    assert perform_job(SendNotificationWorker, send_args(c, :chores, alex)) == :ok
    assert emails() == []

    sam = member_fixture(c.team, %{name: "Sam Rivera"})
    chore(c, sam, %{logged_by_member_id: nil})
    assert perform_job(SendNotificationWorker, send_args(c, :chores, alex)) == :ok
    assert [email] = emails()
    assert listed(email) == ["- Sam Rivera, #{Service.Format.date_short(Date.add(c.day, -1))}"]
  end

  defp send_args(c, kind, member),
    do: c |> args(kind) |> Map.put(:member_id, member.id)

  describe "between dispatch and send" do
    setup c do
      alex = logged_in_manager_fixture(c.team, %{name: "Alex Chen"})
      {:ok, _team} = SaveTeamNotification.save(c.team, :chores, :picked, [alex.id])
      sam = member_fixture(c.team, %{name: "Sam Rivera"})
      chore(c, sam)
      %{alex: alex}
    end

    test "a pick who lost team admin access gets nothing", c do
      c.alex |> Ecto.Changeset.change(d4h_permission: 2) |> Repo.update!()
      assert perform_job(SendNotificationWorker, send_args(c, :chores, c.alex)) == :ok
      assert emails() == []
    end

    test "a kind set to Nobody, or its feature off, sends nothing", c do
      {:ok, _team} = SaveTeamNotification.save(c.team, :chores, :nobody, [])
      assert perform_job(SendNotificationWorker, send_args(c, :chores, c.alex)) == :ok
      assert emails() == []

      {:ok, _team} = SaveTeamNotification.save(c.team, :chores, :picked, [c.alex.id])
      c.team |> Ecto.Changeset.change(chores_enabled: false) |> Repo.update!()
      assert perform_job(SendNotificationWorker, send_args(c, :chores, c.alex)) == :ok
      assert emails() == []
    end

    test "someone picked after the morning's dispatch waits for the next", c do
      Oban.Testing.with_testing_mode(:manual, fn ->
        DispatchNotificationWorker.enqueue(args(c, :chores))
        assert dispatch(c, :chores) == :ok
        morgan = logged_in_manager_fixture(c.team, %{name: "Morgan Ellis"})
        {:ok, _team} = SaveTeamNotification.save(c.team, :chores, :picked, [c.alex.id, morgan.id])

        DispatchNotificationWorker.enqueue(args(c, :chores))

        assert [%{args: %{"member_id" => alex_id}}] =
                 all_enqueued(worker: SendNotificationWorker)

        assert alex_id == c.alex.id
        assert length(all_enqueued(worker: DispatchNotificationWorker)) == 1
      end)
    end

    test "a dispatch run twice queues each send once", c do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert dispatch(c, :chores) == :ok
        assert dispatch(c, :chores) == :ok
        assert length(all_enqueued(worker: SendNotificationWorker)) == 1
      end)
    end

    test "a dispatch that first runs after midnight on the team's clock queues nothing", c do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert dispatch(c, :chores, day: Date.add(c.day, -1)) == :ok
        assert all_enqueued(worker: SendNotificationWorker) == []
      end)
    end

    test "a retry after the team's time zone changed lists the same items", c do
      c.team |> Ecto.Changeset.change(timezone: "Asia/Tokyo") |> Repo.update!()
      assert perform_job(SendNotificationWorker, send_args(c, :chores, c.alex)) == :ok
      assert [email] = emails()
      assert [_one] = listed(email)
    end
  end

  test "certificates on every team admin: one email, without the reader's own", c do
    alex = logged_in_manager_fixture(c.team, %{name: "Alex Chen"})
    {:ok, _team} = SaveTeamNotification.save(c.team, :certificates, :every, [])
    qualification = qualification_fixture(c.team)
    sam = member_fixture(c.team, %{name: "Sam Rivera"})
    certificate_fixture(sam, qualification, %{inserted_at: c.afternoon})
    certificate_fixture(alex, qualification, %{inserted_at: c.afternoon})

    assert dispatch(c, :certificates) == :ok
    assert [email] = emails()
    assert email.subject == "#{c.team.name}: 1 certificate to accept"
    assert [line] = listed(email)
    assert line =~ "- Sam Rivera, "
  end

  test "two picks who share an email get one, without either's items", c do
    alex = logged_in_manager_fixture(c.team, %{name: "Alex Chen", email: "chen@example.com"})
    blake = manager_fixture(c.team, %{name: "Blake Chen", email: "Chen@example.com"})
    {:ok, _team} = SaveTeamNotification.save(c.team, :chores, :picked, [alex.id, blake.id])
    sam = member_fixture(c.team, %{name: "Sam Rivera"})
    chore(c, alex)
    chore(c, blake)
    chore(c, sam)

    assert dispatch(c, :chores) == :ok
    assert [email] = emails()
    assert email.to == [{"Alex Chen", "chen@example.com"}]
    assert [line] = listed(email)
    assert line =~ "- Sam Rivera, "
  end

  test "a pick who lost access sends nothing, though another pick shares their email", c do
    alex = logged_in_manager_fixture(c.team, %{name: "Alex Chen", email: "chen@example.com"})
    blake = manager_fixture(c.team, %{name: "Blake Chen", email: "chen@example.com"})
    {:ok, _team} = SaveTeamNotification.save(c.team, :chores, :picked, [alex.id, blake.id])
    chore(c, member_fixture(c.team, %{name: "Sam Rivera"}))

    alex |> Ecto.Changeset.change(d4h_permission: 2) |> Repo.update!()
    assert perform_job(SendNotificationWorker, send_args(c, :chores, alex)) == :ok
    assert emails() == []
  end

  test "when only the second of two who share an email is picked, it goes to that pick", c do
    logged_in_manager_fixture(c.team, %{name: "Alex Chen", email: "chen@example.com"})
    blake = manager_fixture(c.team, %{name: "Blake Chen", email: "chen@example.com"})
    {:ok, _team} = SaveTeamNotification.save(c.team, :chores, :picked, [blake.id])
    chore(c, member_fixture(c.team, %{name: "Sam Rivera"}))

    assert dispatch(c, :chores) == :ok
    assert [email] = emails()
    assert email.to == [{"Blake Chen", "chen@example.com"}]
  end
end
