defmodule App.SQLiteCopyTest do
  use App.DataCase

  alias App.Accounts.UserPasskey
  alias App.Model.CustomField
  alias App.Model.Organization
  alias App.Model.Team
  alias App.SQLiteCopy
  alias Cloak.Ciphers.AES.GCM
  alias Exqlite.Sqlite3

  @moduletag :tmp_dir

  # Tables as ecto_sqlite3 made them, cut to the columns Postgres has no default for and
  # one of each type.
  @tables """
  CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, inserted_at TEXT);
  CREATE TABLE _litestream_seq (id INTEGER PRIMARY KEY, seq INTEGER);
  CREATE TABLE oban_peers (name TEXT PRIMARY KEY, node TEXT);
  CREATE TABLE organizations (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL,
    short_name TEXT NOT NULL, slug TEXT NOT NULL, inserted_at TEXT NOT NULL,
    updated_at TEXT NOT NULL);
  CREATE TABLE teams (id INTEGER PRIMARY KEY AUTOINCREMENT, organization_id INTEGER,
    name TEXT NOT NULL, subdomain TEXT NOT NULL, d4h_team_id INTEGER NOT NULL,
    d4h_api_host TEXT NOT NULL, lat NUMERIC NOT NULL, member_logins INTEGER NOT NULL,
    watch_standings TEXT NOT NULL, custom_values TEXT, d4h_refreshed_at TEXT,
    inserted_at TEXT NOT NULL, updated_at TEXT NOT NULL);
  CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, email TEXT NOT NULL,
    inserted_at TEXT NOT NULL, updated_at TEXT NOT NULL);
  CREATE TABLE user_passkeys (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
    credential_id BLOB NOT NULL, public_key BLOB NOT NULL, name TEXT NOT NULL,
    inserted_at TEXT NOT NULL, updated_at TEXT NOT NULL);
  CREATE TABLE oban_jobs (id INTEGER PRIMARY KEY AUTOINCREMENT, state TEXT NOT NULL,
    queue TEXT NOT NULL, worker TEXT NOT NULL, args TEXT NOT NULL, errors TEXT NOT NULL,
    tags TEXT NOT NULL, inserted_at TEXT NOT NULL);
  """

  @team """
  INSERT INTO teams VALUES (2000000004, NULL, 'École SAR', 'ecole', 4123456789,
    'api.example.com', 45, 1, '["active", "away"]', '{"7": "a", "8": [1, 2]}',
    '2026-01-15T08:00:00.123456', '2026-01-15T08:00:00.123456', '2026-01-15T08:00:00.000000Z');
  """

  setup %{tmp_dir: dir} do
    path = Path.join(dir, "old.db")
    File.rm(path)
    {:ok, db} = Sqlite3.open(path)
    :ok = Sqlite3.execute(db, @tables)
    on_exit(fn -> Sqlite3.close(db) end)
    %{path: path, sql: fn sql -> :ok = Sqlite3.execute(db, sql) end}
  end

  test "copies every type as the app reads it", %{path: path, sql: sql} do
    sql.(@team)

    sql.("""
    INSERT INTO users VALUES (3, 'a@example.com', '2026-01-15T08:00:00', '2026-01-15T08:00:00');
    INSERT INTO user_passkeys VALUES (9, 3, x'00ff10', x'01', 'Key', '2026-01-15T08:00:00.999',
      '2026-01-15 08:00:00');
    INSERT INTO oban_jobs VALUES (5, 'scheduled', 'default', 'App.Worker.PruneEventsWorker',
      '{"id": 1}', '[{"attempt": 1}]', '["a"]', '2026-01-15T08:00:00.000000');
    """)

    assert %{tables: tables, only_in_postgres: extra} = report = SQLiteCopy.run(Repo, path)
    assert "members" in extra and "teams.lng" in extra
    assert SQLiteCopy.format(report) =~ "5 tables, 4 rows, all equal"

    assert Map.new(tables, &{&1.name, &1.rows}) == %{
             "oban_jobs" => 1,
             "organizations" => 0,
             "teams" => 1,
             "user_passkeys" => 1,
             "users" => 1
           }

    assert %Team{name: "École SAR", d4h_team_id: 4_123_456_789, lat: 45.0, member_logins: true} =
             team = Repo.get!(Team, 2_000_000_004)

    assert team.watch_standings == ["active", "away"]
    assert team.custom_values == %{"7" => "a", "8" => [1, 2]}
    assert team.inserted_at == ~U[2026-01-15 08:00:00.123456Z]

    assert %UserPasskey{credential_id: <<0, 255, 16>>, inserted_at: ~U[2026-01-15 08:00:00Z]} =
             Repo.get!(UserPasskey, 9)

    assert %Oban.Job{state: "scheduled", args: %{"id" => 1}, errors: [%{"attempt" => 1}]} =
             Repo.get!(Oban.Job, 5)
  end

  test "ids go on from the highest ever given", %{path: path, sql: sql} do
    sql.(@team)
    sql.("UPDATE sqlite_sequence SET seq = 2000000009 WHERE name = 'teams';")

    %{tables: tables} = SQLiteCopy.run(Repo, path)

    assert %{next_id: 2_000_000_010} = Enum.find(tables, &(&1.name == "teams"))
    assert %{next_id: 1} = Enum.find(tables, &(&1.name == "organizations"))
    assert App.DataFixtures.team_fixture().id == 2_000_000_010
  end

  test "copies more rows than go in one statement", %{path: path, sql: sql} do
    sql.("""
    WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1234)
    INSERT INTO organizations (name, short_name, slug, inserted_at, updated_at)
    SELECT 'Org ' || i, 'O', 'org' || i, '2026-01-15T08:00:00', '2026-01-15T08:00:00' FROM n;
    """)

    SQLiteCopy.run(Repo, path)
    assert Repo.aggregate(Organization, :count) == 1234
  end

  test "replace: true empties the database first, and keeps it when the copy fails",
       %{path: path, sql: sql} do
    old = App.DataFixtures.team_fixture()
    sql.(@team <> "CREATE TABLE old (id INTEGER);")

    assert_raise SQLiteCopy.Error, fn -> SQLiteCopy.run(Repo, path, replace: true) end
    assert Team |> Repo.all() |> Enum.map(& &1.id) == [old.id]

    for _time <- 1..2, do: SQLiteCopy.run(Repo, path, replace: true, skip: ["old"])
    assert Team |> Repo.all() |> Enum.map(& &1.id) == [2_000_000_004]
  end

  test "Release.copy_sqlite/2 brings a job that is retrying, and Oban can read it", %{
    path: path,
    sql: sql
  } do
    sql.("""
    INSERT INTO oban_jobs VALUES (5, 'retryable', 'default', 'App.Worker.PruneEventsWorker',
      '{"id": 1}', '["{\\"attempt\\":1}"]', '[]', '2026-01-15T08:00:00.000000');
    """)

    App.Release.copy_sqlite(Repo, path)
    assert [%Oban.Job{errors: [%{"attempt" => 1}], args: %{"id" => 1}}] = Repo.all(Oban.Job)
  end

  describe "Release.copy_sqlite/2 on staging" do
    setup %{sql: sql} do
      for {key, value} <- [
            {App.Staging, on: true},
            {:records_host, "staging-records.example.com"}
          ] do
        Application.put_env(:sarduty, key, value)
        on_exit(fn -> Application.delete_env(:sarduty, key) end)
      end

      sql.(@team)
      sql.("UPDATE teams SET d4h_api_host = 'records.sarduty.com';")

      sql.("""
      INSERT INTO oban_jobs VALUES (5, 'scheduled', 'default', 'App.Worker.PruneEventsWorker',
        '{}', '[]', '[]', '2026-01-15T08:00:00.000000');
      """)
    end

    test "leaves waiting jobs behind and moves its Records teams", %{path: path} do
      report = App.Release.copy_sqlite(Repo, path)
      assert SQLiteCopy.format(report) =~ "Left behind: oban_jobs"
      assert Repo.aggregate(Oban.Job, :count) == 0
      assert [%{d4h_api_host: "staging-records.example.com"}] = Repo.all(Team)
    end

    # What broke staging's pages on 2026-12-17, though every row compared equal.
    test "a list of maps comes out as maps", %{path: path, sql: sql} do
      sql.("""
      CREATE TABLE custom_fields (id INTEGER PRIMARY KEY AUTOINCREMENT, team_id INTEGER NOT NULL,
        d4h_custom_field_id INTEGER NOT NULL, target TEXT NOT NULL, title TEXT NOT NULL,
        field_type TEXT NOT NULL, options TEXT NOT NULL, inserted_at TEXT NOT NULL,
        updated_at TEXT NOT NULL);
      INSERT INTO custom_fields VALUES (1, 2000000004, 7, 'member', 'Shirt', 'singleChoice',
        '["{\\"id\\":1,\\"label\\":\\"{S}\\"}", "{\\"id\\":2,\\"label\\":\\"L\\"}"]',
        '2026-01-15T08:00:00', '2026-01-15T08:00:00');
      """)

      App.Release.copy_sqlite(Repo, path)

      assert [%{options: [%{"id" => 1, "label" => "{S}"}, %{"id" => 2, "label" => "L"}]}] =
               Repo.all(CustomField)
    end

    test "copies nothing when the app can't read a row", %{path: path, sql: sql} do
      sql.(~s(UPDATE teams SET watch_standings = '[{"a": 1}]';))

      assert_raise ArgumentError, ~r/cannot load/, fn -> App.Release.copy_sqlite(Repo, path) end
      assert Repo.all(Team) == []
    end

    test "copies nothing when CLOAK_KEY doesn't open the keys", %{path: path, sql: sql} do
      key = [tag: "AES.GCM.V1", iv_length: 12, key: :crypto.strong_rand_bytes(32)]
      {:ok, other} = GCM.encrypt("key", key)

      sql.("""
      ALTER TABLE teams ADD COLUMN d4h_access_key TEXT;
      UPDATE teams SET d4h_access_key = '#{Base.encode64(other)}';
      """)

      old = App.DataFixtures.team_fixture()

      assert_raise RuntimeError, ~r/CLOAK_KEY/, fn -> App.Release.copy_sqlite(Repo, path) end
      assert Team |> Repo.all() |> Enum.map(& &1.id) == [old.id]
      assert App.DataFixtures.team_fixture().id == old.id + 1
    end
  end

  describe "stops with nothing copied" do
    test "when a table has rows", %{path: path, sql: sql} do
      sql.(@team)
      App.DataFixtures.team_fixture()
      assert_refused(path, "It has rows in teams.", 1)
    end

    test "when Postgres lacks a column or a table", %{path: path, sql: sql} do
      sql.("ALTER TABLE teams ADD COLUMN motto TEXT; CREATE TABLE old (id INTEGER);")
      assert_refused(path, "Postgres has no old, teams.motto.")
    end

    test "when a value is not its column's type", %{path: path, sql: sql} do
      sql.(@team <> "UPDATE teams SET member_logins = 'yes';")
      assert_refused(path, ~s(teams.member_logins in row 2000000004 is not a bool: "yes"))
    end

    test "when text has a null character", %{path: path, sql: sql} do
      sql.(@team <> "UPDATE teams SET name = 'a' || char(0) || 'b';")
      assert_refused(path, "teams.name in row 2000000004 is not a text")
    end

    test "when a row points nowhere", %{path: path, sql: sql} do
      sql.(@team <> "UPDATE teams SET organization_id = 7;")
      error = assert_raise Postgrex.Error, fn -> SQLiteCopy.run(Repo, path) end
      assert Exception.message(error) =~ "teams_organization_id_fkey"
    end

    test "when Postgres kept something else", %{path: path, sql: sql} do
      sql.(@team)

      Repo.query!("""
      CREATE FUNCTION shout() RETURNS trigger LANGUAGE plpgsql
      AS $$ BEGIN NEW.name = upper(NEW.name); RETURN NEW; END $$
      """)

      Repo.query!(
        "CREATE TRIGGER shout BEFORE INSERT ON teams FOR EACH ROW EXECUTE FUNCTION shout()"
      )

      assert_refused(path, "teams differs after the copy", 0)
    end

    defp assert_refused(path, message, teams \\ 0) do
      error = assert_raise SQLiteCopy.Error, fn -> SQLiteCopy.run(Repo, path) end
      assert error.message =~ message
      assert Repo.aggregate(Team, :count) == teams
    end
  end
end
