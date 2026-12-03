defmodule App.Repo.Migrations.CreateTeamNotifications do
  use Ecto.Migration

  # Notifications (#847): who on a team gets each email, and the team admins picked for
  # it. No row is the kind's default, Nobody. Team contacts (#780) become Get help's
  # picks, but only a contact who is now a team admin who has logged in: a member of the
  # team with D4H Owner (0) or Editor (1) access, current, not retiring, whose email,
  # trimmed and in lowercase, is a user's that has been seen or is a SAR Duty admin.
  def up do
    create table(:team_notifications) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :who, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:team_notifications, [:team_id, :kind])

    create table(:team_notification_members) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:team_notification_members, [:team_id, :kind, :member_id])
    create index(:team_notification_members, [:member_id])

    flush()

    execute("""
    CREATE TEMP TABLE carried_contacts AS
    SELECT DISTINCT t.id AS team_id, m.id AS member_id
    FROM teams t
    JOIN members m ON m.id IN (t.first_contact_id, t.second_contact_id) AND m.team_id = t.id
    WHERE m.d4h_permission IN (0, 1)
      AND (m.left_at IS NULL OR m.left_at > strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
      AND (m.d4h_status IS NULL OR m.d4h_status != 'RETIRED')
      AND m.email IS NOT NULL AND trim(m.email) != ''
      AND m.id NOT IN (
        SELECT gm.member_id FROM group_members gm
        JOIN groups g ON g.id = gm.group_id
        JOIN teams rt ON rt.id = g.team_id AND g.d4h_group_id = rt.retiring_d4h_group_id
      )
      AND EXISTS (
        SELECT 1 FROM users u
        WHERE lower(u.email) = lower(trim(m.email))
          AND (u.last_seen_at IS NOT NULL OR u.is_admin)
      )
    """)

    execute("""
    INSERT INTO team_notifications (team_id, kind, who, inserted_at, updated_at)
    SELECT DISTINCT team_id, 'get_help', 'picked',
      strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
    FROM carried_contacts
    """)

    execute("""
    INSERT INTO team_notification_members (team_id, kind, member_id, inserted_at, updated_at)
    SELECT team_id, 'get_help', member_id,
      strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
    FROM carried_contacts
    """)

    execute("DROP TABLE carried_contacts")

    alter table(:teams) do
      remove :first_contact_id
      remove :second_contact_id
    end
  end

  # The first two of Get help's picks, by id, come back as the contacts.
  def down do
    alter table(:teams) do
      add :first_contact_id, references(:members, on_delete: :nilify_all)
      add :second_contact_id, references(:members, on_delete: :nilify_all)
    end

    flush()

    execute("""
    UPDATE teams SET
      first_contact_id = (
        SELECT member_id FROM team_notification_members
        WHERE team_id = teams.id AND kind = 'get_help' ORDER BY member_id LIMIT 1
      ),
      second_contact_id = (
        SELECT member_id FROM team_notification_members
        WHERE team_id = teams.id AND kind = 'get_help' ORDER BY member_id LIMIT 1 OFFSET 1
      )
    """)

    drop table(:team_notification_members)
    drop table(:team_notifications)
  end
end
