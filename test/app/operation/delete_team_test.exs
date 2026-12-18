defmodule App.Operation.DeleteTeamTest do
  # Not async: the store tests change the app's config.
  use App.DataCase, async: false

  import App.AccountsFixtures
  import App.DataFixtures
  import Swoosh.TestAssertions

  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.FileStoreOff
  alias App.Model.Event
  alias App.Model.PublishedPDF
  alias App.Model.Team
  alias App.Operation.AddOwnPhoto
  alias App.Operation.DeleteTeam
  alias App.RecordsStub
  alias App.Repo
  alias App.Worker.SyncTeamChangesWorker

  # A team with a row in most kinds of table, reached through team_id and through
  # parents that have none (attendances, group members, awards, letters, certificates,
  # saved PDFs).
  defp full_team(name) do
    team = team_fixture(%{name: name})
    member = member_fixture(team)
    activity = activity_fixture(team)
    attendance_fixture(activity, member)
    qualification = qualification_fixture(team)
    qualification_award_fixture(qualification, member)
    certificate_fixture(member, qualification)
    group = group_fixture(team)
    group_member_fixture(group, member)
    endorsement = endorsement_fixture(team)
    endorsement_qualification_fixture(endorsement, qualification)
    group_rule_fixture(group, endorsement)
    member_card_fixture(member)
    # A letter, and the one it replaced (#970).
    old = tax_credit_letter_fixture(member)
    pdf = %{content: "%PDF-1.7", title: "A PDF", filename: "a.pdf"}
    attrs = %{team_id: team.id, name: old.name, subject: old.subject, member_id: member.id}

    {:ok, _pdf} =
      attrs
      |> Map.put(:code, PublishedPDF.generate_code())
      |> PublishedPDF.publish(%{attachment: pdf}, old.id)

    item = equipment_item_fixture(team)
    equipment_usage_fixture(activity, item)
    template_fixture(team, "Truck 1", [item])
    chore_fixture(member, chore_category_fixture(team))
    away_period_fixture(member, ~D[2026-01-01], ~D[2026-01-31])
    safety_report_fixture(team, %{activity_id: activity.id})
    safety_report_category_fixture(team)
    safety_report_severity_fixture(team)
    team
  end

  setup do
    %{admin: make_admin(user_fixture()), team: full_team("Coast Range SAR")}
  end

  test "deletes every row the team has, and leaves other teams alone", %{
    admin: admin,
    team: team
  } do
    other = full_team("Valley SAR")
    other_counts = DeleteTeam.row_counts(other)
    assert map_size(DeleteTeam.row_counts(team)) > 15

    assert {:ok, %{rows: rows, snapshot: "deleted_team_" <> _}} =
             DeleteTeam.call(team, "coast range sar ", admin)

    assert rows > 15

    refute Repo.get(Team, team.id)
    assert DeleteTeam.row_counts(team) == %{}
    assert DeleteTeam.row_counts(other) == other_counts
    # The sandbox never commits, so check the keys the commit would.
    assert Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")
  end

  test "refuses a name that doesn't match", %{admin: admin, team: team} do
    assert {:error, :name_mismatch} = DeleteTeam.call(team, "Coast Range", admin)
    assert Repo.get(Team, team.id)
  end

  test "records the delete and emails the admins", %{admin: admin, team: team} do
    {:ok, _deleted} = DeleteTeam.call(team, team.name, admin)

    assert %Event{user_id: user_id, data: %{"subdomain" => subdomain, "reason" => "admin"}} =
             Repo.get_by!(Event, kind: :team_deleted)

    assert user_id == admin.id
    assert subdomain == team.subdomain
    assert_email_sent(subject: "Team deleted from SAR Duty: Coast Range SAR")
  end

  test "purge/2 with no user records the reason and emails nobody", %{team: team} do
    assert {:ok, %{snapshot: nil}} = DeleteTeam.purge(team, reason: :admin)

    assert %Event{user_id: nil, data: %{"reason" => "admin"}} =
             Repo.get_by!(Event, kind: :team_deleted)

    assert_no_email_sent()
  end

  test "a demo's delete records demo_deleted, not team_deleted (#857)", %{
    team: team
  } do
    assert {:ok, _result} = DeleteTeam.purge(team, reason: :demo)

    assert %Event{data: %{"reason" => "demo"}} = Repo.get_by!(Event, kind: :demo_deleted)
    refute Repo.get_by(Event, kind: :team_deleted)
  end

  test "deletes the team's waiting jobs and leaves another team's", %{team: team} do
    other = team_fixture()

    # Inserted as they wait, since tests run jobs inline.
    %{"team_id" => team.id} |> SyncTeamChangesWorker.new() |> Repo.insert!()
    %{"team_id" => other.id} |> SyncTeamChangesWorker.new() |> Repo.insert!()

    {:ok, _deleted} = DeleteTeam.purge(team, reason: :admin)

    assert [%{args: %{"team_id" => other_id}}] = Repo.all(Oban.Job)
    assert other_id == other.id
  end

  test "deletes the team's files in the store, and leaves another team's", %{team: team} do
    photo = member_photo_fixture(member_fixture(team))
    kept = member_photo_fixture(member_fixture(team_fixture()))
    team = team_logo_fixture(team)

    {:ok, _deleted} = DeleteTeam.purge(team, reason: :demo)

    assert AddOwnPhoto.bytes(photo) == nil
    assert team |> Team.logo_key() |> FileStore.get() == {:error, :not_found}
    assert is_binary(AddOwnPhoto.bytes(kept))
  end

  describe "a delete with a snapshot" do
    @now ~U[2026-12-07 12:00:00Z]
    @old DateTime.add(@now, -8, :day)

    test "keeps the team's rows and files, and nobody else's", %{team: team} do
      full_team("Valley SAR")
      photo = member_photo_fixture(member_fixture(team))
      counts = DeleteTeam.row_counts(team)

      {:ok, %{snapshot: copy}} = DeleteTeam.purge(team, reason: :admin, snapshot: true)

      assert DeleteTeam.copies() |> Enum.map(&elem(&1, 0)) == [copy]
      assert is_binary(AddOwnPhoto.bytes(photo))

      for {table, _where} <- DeleteTeam.scopes(team.id) do
        %{rows: [[count]]} = Repo.query!(~s|SELECT count(*) FROM "#{copy}"."#{table}"|)
        assert {table, count} == {table, Map.get(counts, table, 0)}
      end
    end

    test "its files go with the snapshot, unless the team is back or a newer one holds it",
         %{team: back} do
      [gone, twice] = [9_000_001, 9_000_002]
      for id <- [gone, back.id, twice], do: snapshot!(id, @old)
      newer = snapshot!(twice, @now)
      [gone_file, back_file, twice_file] = Enum.map([gone, back.id, twice], &file!/1)

      assert DeleteTeam.prune_snapshots(@now) == 3

      assert DeleteTeam.copies() == [{newer, twice, @now}]
      assert FileStore.get(gone_file) == {:error, :not_found}
      assert {:ok, _bytes} = FileStore.get(back_file)
      assert {:ok, _bytes} = FileStore.get(twice_file)
    end

    test "a snapshot whose files the store refuses to delete waits" do
      copy = snapshot!(9_000_001, @old)
      FileStoreOff.use_s3()

      Req.Test.stub(
        FileStore,
        &Plug.Conn.send_resp(&1, 403, "<Error><Code>AccessDenied</Code></Error>")
      )

      assert DeleteTeam.prune_snapshots(@now) == 0
      assert DeleteTeam.copies() == [{copy, 9_000_001, @old}]
    end

    test "a copy's name holds its team and its time, and no other schema reads as one" do
      name = DeleteTeam.copy_name(15, @now)
      assert name == "deleted_team_15_20261207120000"
      assert DeleteTeam.parse_copy(name) == {:ok, {15, @now}}
      assert DeleteTeam.parse_copy("deleted_team_15") == :error
      assert DeleteTeam.parse_copy("public") == :error
    end

    defp snapshot!(team_id, taken_at) do
      schema = DeleteTeam.copy_name(team_id, taken_at)
      DeleteTeam.write_copy(schema, team_id)
      schema
    end

    defp file!(team_id) do
      key = FileStore.key(:teams, team_id, :member_photo, FileStore.new_token(), "taken.jpg")
      :ok = FileStore.put(key, "photo", "image/jpeg")
      key
    end
  end

  describe "a team on SAR Duty Records" do
    setup do
      %{records_team: team_fixture(%{name: "Fjord SAR", d4h_api_host: D4H.records_host()})}
    end

    test "goes from Records first, held there 7 days", %{admin: admin, records_team: team} do
      RecordsStub.stub(fn "DELETE", _path, _body -> {200, %{"deletesOn" => "2026-11-12"}} end)

      assert {:ok, _deleted} = DeleteTeam.call(team, "Fjord SAR", admin)

      path = "/v3/sarduty/teams/#{team.d4h_team_id}"
      assert_received {:records, "DELETE", ^path, nil}
      refute Repo.get(Team, team.id)
      assert %Event{data: %{"records" => true}} = Repo.get_by!(Event, kind: :team_deleted)

      assert_email_sent(fn email ->
        assert email.text_body =~ "Its SAR Duty Records team is switched off, and goes in 7 days."
      end)
    end

    test "a team Records doesn't have goes", %{records_team: team} do
      RecordsStub.stub(fn "DELETE", _path, _body -> {404, %{"title" => "Not Found"}} end)
      assert {:ok, _deleted} = DeleteTeam.purge(team, reason: :admin)
      refute Repo.get(Team, team.id)
    end

    test "a refusal deletes nothing", %{admin: admin, records_team: team} do
      RecordsStub.stub(fn "DELETE", _path, _body -> {500, %{"title" => "Down"}} end)

      assert {:error, %D4H.Error{}} = DeleteTeam.call(team, "Fjord SAR", admin)
      assert Repo.get(Team, team.id)
      refute Repo.get_by(Event, kind: :team_deleted)
      assert_no_email_sent()
    end
  end

  defp tables do
    %{rows: rows} =
      Repo.query!(
        "SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND tablename NOT IN ('schema_migrations', 'teams')"
      )

    List.flatten(rows)
  end

  defp columns(table) do
    %{rows: rows} =
      Repo.query!(
        "SELECT column_name FROM information_schema.columns WHERE table_schema = 'public' AND table_name = $1",
        [table]
      )

    List.flatten(rows)
  end

  defp keys(table) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT a.attname, c.confrelid::regclass::text
        FROM pg_constraint c JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
        WHERE c.contype = 'f' AND c.conrelid = $1::text::regclass
        """,
        [table]
      )

    Enum.map(rows, &List.to_tuple/1)
  end

  # A new table with a team_id belongs in @team_tables. Don't skip this: a team deleted
  # without it leaves rows behind, or fails the delete at commit.
  test "every table with a team_id is deleted" do
    with_team_id = tables() |> Enum.filter(&("team_id" in columns(&1))) |> Enum.sort()
    assert Enum.sort(DeleteTeam.team_tables()) == with_team_id
  end

  test "every row hanging off a team's rows without a team_id is deleted" do
    team_tables = DeleteTeam.team_tables()

    hanging =
      for table <- tables(),
          "team_id" not in columns(table),
          {key, parent} <- keys(table),
          parent in team_tables,
          do: {table, key, parent}

    assert Enum.sort(DeleteTeam.child_tables()) == Enum.sort(hanging)
  end
end
