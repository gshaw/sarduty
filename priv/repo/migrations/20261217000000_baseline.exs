defmodule App.Repo.Migrations.Baseline do
  @moduledoc """
  Every table as the 199 SQLite migrations left them, for the move to Postgres (#109).

  Text is `text`, never `varchar(255)`: SQLite never held anyone to a length. Lists and maps
  are `jsonb`. A d4h id is a `bigint`, and a number that's added up is an `integer`, so its
  sum comes back as an integer rather than a Decimal.
  """

  use Ecto.Migration

  def change do
    # A login finds its user whatever the case of the email.
    execute("CREATE EXTENSION IF NOT EXISTS citext", "")

    Oban.Migration.up()

    create table(:organizations) do
      add :name, :text, null: false
      add :short_name, :text, null: false
      add :slug, :text, null: false
      add :website, :text
      add :primary_hours_tag, :text
      add :secondary_hours_tag, :text
      add :other_hours_tag, :text
      add :timezone, :text, default: "America/Vancouver", null: false
      add :records_organization_id, :bigint
      add :logo_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:organizations, [:slug])

    create table(:rate_counts, primary_key: false) do
      add :expires_at, :utc_datetime, null: false, primary_key: true
      add :key, :text, null: false, primary_key: true
      add :count, :integer, null: false
    end

    create table(:teams) do
      add :name, :text, null: false
      add :subdomain, :text, null: false
      add :d4h_team_id, :bigint, null: false
      add :d4h_api_host, :text, null: false
      add :mailing_address, :text
      add :lat, :float, default: 0.0, null: false
      add :lng, :float, default: 0.0, null: false
      add :timezone, :text, default: "America/Vancouver", null: false
      add :d4h_refreshed_at, :utc_datetime_usec
      add :authorized_by_name, :text
      add :d4h_access_key, :text
      add :d4h_refresh_result, :text
      add :d4h_access_key_saved_at, :utc_datetime_usec
      add :d4h_access_key_owner, :text
      add :d4h_access_key_member_id, :bigint
      add :organization_id, references(:organizations, on_delete: :nilify_all)
      add :d4h_synced_at, :utc_datetime_usec
      add :d4h_sync_state, :map
      add :authorized_by_title, :text
      add :authorized_by_phone, :text
      add :authorized_by_email, :text
      add :member_logins, :boolean, default: false, null: false
      add :id_cards_enabled, :boolean, default: false, null: false
      add :primary_hours_tag, :text
      add :secondary_hours_tag, :text
      add :other_hours_tag, :text
      add :not_seen_days, :integer, default: 90
      add :watch_d4h_group_id, :bigint
      add :watch_standings, :map, default: fragment("'[\"active\"]'::jsonb"), null: false
      add :chores_enabled, :boolean, default: false, null: false
      add :certificates_enabled, :boolean, default: false, null: false
      add :d4h_whiteboard, :boolean, default: true, null: false
      add :retiring_d4h_group_id, :bigint
      add :whiteboard_enabled, :boolean, default: false, null: false
      add :legal_name, :text
      add :abbreviated_name, :text
      add :d4h_permissions, :map
      add :d4h_permissions_checked_at, :utc_datetime_usec
      add :travel_enabled, :boolean, default: false, null: false
      add :every_member_card, :boolean, default: false, null: false
      add :city, :text
      add :postal_code, :text
      add :member_photos_enabled, :boolean, default: false, null: false
      add :custom_values, :map
      add :logo_at, :utc_datetime_usec
      add :forms_enabled, :boolean, default: false, null: false
      add :safety_reports_enabled, :boolean, default: false, null: false
      add :d4h_safety_reports, :boolean, default: true, null: false
      add :files_enabled, :boolean, default: false, null: false
      add :checklists_enabled, :boolean, default: false, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:teams, [:d4h_team_id])
    create index(:teams, [:organization_id])

    create table(:activities) do
      add :team_id, references(:teams), null: false
      add :d4h_activity_id, :bigint, null: false
      add :ref_id, :text
      add :tracking_number, :text
      add :is_published, :boolean, null: false
      add :title, :text, null: false
      add :description, :text
      add :activity_kind, :text, null: false
      add :started_at, :utc_datetime, null: false
      add :finished_at, :utc_datetime, null: false
      add :address, :text
      add :coordinate, :text
      add :hours_kind, :text
      add :tags, :map
      add :deleted_at, :utc_datetime
      add :attendance_sent_at, :utc_datetime_usec
      add :custom_values, :map
      add :enough_at, :integer
      add :full_at, :integer

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:activities, [:team_id, :d4h_activity_id])
    create index(:activities, [:team_id, :started_at])

    create table(:chore_categories) do
      add :team_id, references(:teams), null: false
      add :title, :text, null: false
      add :hours, :text, null: false
      add :archived_at, :utc_datetime_usec
      add :description, :text

      timestamps(type: :utc_datetime_usec)
    end

    create index(:chore_categories, [:team_id])

    create table(:custom_field_bundles) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_bundle_id, :bigint, null: false
      add :title, :text, null: false
      add :target, :text, null: false
      add :ordering, :integer, default: 0, null: false
      add :owner_type, :text
      add :owner_id, :bigint

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:custom_field_bundles, [:team_id, :d4h_bundle_id])

    create table(:d4h_file_copies) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_document_id, :bigint, null: false
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create unique_index(:d4h_file_copies, [:team_id, :d4h_document_id])

    create table(:endorsements) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :on_card, :boolean, default: false, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:endorsements, [:team_id, :name])

    create table(:equipment_brands) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_brand_id, :bigint, null: false
      add :title, :text
      add :organization_owned, :boolean, default: false, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_brands, [:team_id, :d4h_brand_id])

    create table(:equipment_kinds) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_kind_id, :bigint, null: false
      add :title, :text
      add :item_type, :text
      add :d4h_category_id, :bigint
      add :organization_owned, :boolean, default: false, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_kinds, [:team_id, :d4h_kind_id])

    create table(:equipment_models) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_model_id, :bigint, null: false
      add :d4h_brand_id, :bigint
      add :title, :text
      add :organization_owned, :boolean, default: false, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_models, [:team_id, :d4h_model_id])

    create table(:equipment_places) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_location_id, :bigint, null: false
      add :title, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_places, [:team_id, :d4h_location_id])

    create table(:equipment_retired_reasons) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_retired_reason_id, :bigint, null: false
      add :title, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_retired_reasons, [:team_id, :d4h_retired_reason_id])

    create table(:group_rules) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_group_id, :bigint, null: false
      add :kind, :text, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:group_rules, [:team_id, :d4h_group_id])

    create table(:groups) do
      add :team_id, references(:teams), null: false
      add :d4h_group_id, :bigint, null: false
      add :title, :text, null: false
      add :organization_owned, :boolean, default: false, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:groups, [:team_id, :d4h_group_id])

    create table(:location_bookmarks) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_location_bookmark_id, :bigint, null: false
      add :title, :text, null: false
      add :address, :text
      add :coordinate, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:location_bookmarks, [:team_id, :d4h_location_bookmark_id])

    create table(:members) do
      add :team_id, references(:teams), null: false
      add :d4h_member_id, :bigint, null: false
      add :ref_id, :text
      add :name, :text, null: false
      add :email, :text
      add :phone, :text
      add :address, :text
      add :position, :text
      add :joined_at, :utc_datetime
      add :left_at, :utc_datetime
      add :d4h_permission, :integer
      add :d4h_status, :text
      add :not_a_person, :boolean, default: false, null: false
      add :primary_emergency_contact, :map
      add :secondary_emergency_contact, :map
      add :invitation_reminders, :boolean, default: true, null: false
      add :custom_values, :map
      add :has_photo, :boolean, default: false, null: false
      add :photo_changed_at, :utc_datetime
      add :email_problem, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:members, [:team_id, :d4h_member_id])

    create table(:outbox_messages) do
      add :team_id, references(:teams, on_delete: :delete_all)
      add :kind, :text, null: false
      add :from, :text
      add :to, :text, null: false
      add :subject, :text
      add :body, :text
      add :html_body, :text
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:outbox_messages, [:team_id, :inserted_at])

    create table(:qualifications) do
      add :team_id, references(:teams), null: false
      add :d4h_qualification_id, :bigint, null: false
      add :title, :text, null: false
      add :expires_months_default, :integer
      add :organization_owned, :boolean, default: false, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:qualifications, [:team_id, :d4h_qualification_id])

    create table(:route_distances) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :origin, :text, null: false
      add :destination, :text, null: false
      add :metres, :integer
      add :inserted_at, :utc_datetime, null: false
    end

    create unique_index(:route_distances, [:team_id, :origin, :destination])

    create table(:safety_report_categories) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_category_id, :bigint, null: false
      add :title, :text, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:safety_report_categories, [:team_id, :d4h_category_id])

    create table(:safety_report_severities) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_severity_id, :bigint, null: false
      add :title, :text, null: false
      add :score, :integer

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:safety_report_severities, [:team_id, :d4h_severity_id])

    create table(:tags) do
      add :team_id, references(:teams), null: false
      add :d4h_tag_id, :bigint, null: false
      add :title, :text, null: false
      add :owner_type, :text
      add :owner_id, :bigint

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:tags, [:team_id, :d4h_tag_id])

    create table(:team_notifications) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :kind, :text, null: false
      add :who, :text, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:team_notifications, [:team_id, :kind])

    create table(:templates) do
      add :team_id, references(:teams), null: false
      add :title, :text, null: false
      add :activity_kind, :text
      add :custom_values, :map
      add :activity_title, :text
      add :start_time, :time
      add :duration_minutes, :integer
      add :place, :text
      add :coordinate, :text
      add :hours, :text, default: "primary", null: false
      add :description, :text
      add :enough_at, :integer
      add :full_at, :integer

      timestamps(type: :utc_datetime_usec)
    end

    create index(:templates, [:team_id])

    create table(:users) do
      add :email, :citext, null: false
      add :is_admin, :boolean, default: false, null: false
      add :last_seen_at, :utc_datetime
      add :last_team_id, references(:teams, on_delete: :nilify_all)
      add :maps_app, :text, default: "google", null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:users, [:email])

    create table(:whiteboard_notes) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_whiteboard_note_id, :bigint, null: false
      add :text, :text, null: false
      add :url, :text
      add :important, :boolean, default: false, null: false
      add :owner_kind, :text, default: "team", null: false
      add :archived_at, :utc_datetime
      add :d4h_created_at, :utc_datetime

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:whiteboard_notes, [:team_id, :d4h_whiteboard_note_id])

    create table(:activity_updates) do
      add :team_id, references(:teams), null: false
      add :activity_id, references(:activities, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :sent_by_user_id, references(:users, on_delete: :nilify_all)
      add :message, :text, null: false
      add :sent_at, :utc_datetime_usec, null: false
      add :status, :text, null: false
      add :error, :text
      add :kind, :text, default: "update", null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:activity_updates, [:team_id])
    create index(:activity_updates, [:member_id])

    create table(:ai_asks) do
      add :team_id, references(:teams, on_delete: :delete_all)
      add :organization_id, references(:organizations, on_delete: :delete_all)
      add :user_id, references(:users, on_delete: :nilify_all)
      add :kind, :text, null: false
      add :ask, :text
      add :model, :text, null: false
      add :input_tokens, :integer, default: 0, null: false
      add :cache_write_tokens, :integer, default: 0, null: false
      add :cache_read_tokens, :integer, default: 0, null: false
      add :output_tokens, :integer, default: 0, null: false
      add :cost_microdollars, :integer, default: 0, null: false
      add :turns, :integer, default: 0, null: false
      add :duration_ms, :bigint
      add :outcome, :text, null: false
      add :asked_at, :utc_datetime_usec, null: false
      add :tool_calls, :map
    end

    create index(:ai_asks, [:asked_at])
    create index(:ai_asks, [:team_id, :asked_at])
    create index(:ai_asks, [:user_id])
    create index(:ai_asks, [:organization_id, :asked_at])

    create constraint(:ai_asks, :ai_asks_one_owner,
             check: "(team_id IS NULL) <> (organization_id IS NULL)"
           )

    create table(:ai_settings) do
      add :access, :text, default: "off", null: false
      add :monthly_budget_cents, :integer, null: false
      add :updated_by_id, references(:users, on_delete: :nilify_all)
      add :report_model, :text, default: "claude-sonnet-5-5", null: false
      add :form_model, :text, default: "claude-opus-5-5", null: false
      add :report_next_asks, :integer, default: 2, null: false
      add :form_next_asks, :integer, default: 2, null: false
      add :asks_per_day, :integer, default: 100, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create table(:attendance_scans) do
      add :team_id, references(:teams), null: false
      add :activity_id, references(:activities), null: false
      add :member_id, references(:members), null: false
      add :recorded_by_user_id, references(:users, on_delete: :nilify_all)
      add :recorded_by_member_id, references(:members, on_delete: :nilify_all)
      add :kind, :text, null: false
      add :method, :text, null: false
      add :scanned_at, :utc_datetime_usec, null: false
      add :override_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:attendance_scans, [:activity_id, :member_id])

    create table(:attendances) do
      add :member_id, references(:members), null: false
      add :activity_id, references(:activities), null: false
      add :d4h_attendance_id, :bigint, null: false
      add :duration_in_minutes, :integer, null: false
      add :started_at, :utc_datetime
      add :finished_at, :utc_datetime
      add :status, :text, null: false
      add :replied_at, :utc_datetime

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:attendances, [:member_id, :d4h_attendance_id])
    create unique_index(:attendances, [:activity_id, :d4h_attendance_id])
    create index(:attendances, [:member_id, :status, :started_at])

    create index(
             :attendances,
             [:activity_id, :status, :started_at, :member_id, :duration_in_minutes],
             name: :attendances_activity_id_status_index
           )

    create table(:attention_snoozes) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :key, :text, null: false
      add :ids, :map, null: false
      add :until, :utc_datetime, null: false
      add :user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:attention_snoozes, [:team_id, :key])
    create index(:attention_snoozes, [:user_id])

    create table(:change_sets) do
      add :team_id, references(:teams), null: false
      add :source, :text, null: false
      add :activity_id, references(:activities)
      add :group_id, references(:groups, on_delete: :nilify_all)
      add :proposed_by_user_id, references(:users, on_delete: :nilify_all)
      add :applied_by_user_id, references(:users, on_delete: :nilify_all)
      add :applied_at, :utc_datetime_usec
      add :summary, :text
      add :discarded_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:change_sets, [:team_id, :inserted_at])

    create table(:checklists) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :lines, :map, null: false
      add :readings, :map, null: false
      add :covers, :text, null: false
      add :d4h_kind_id, :bigint
      add :d4h_model_id, :bigint
      add :how_often, :text, null: false
      add :how_often_set_at, :utc_datetime_usec, null: false
      add :everyone, :boolean, default: false, null: false
      add :group_id, references(:groups, on_delete: :nilify_all)
      add :contents, :boolean, default: false, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:checklists, [:team_id])
    create index(:checklists, [:group_id])

    create table(:chore_category_tags) do
      add :chore_category_id, references(:chore_categories, on_delete: :delete_all), null: false
      add :tag_id, references(:tags, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:chore_category_tags, [:chore_category_id, :tag_id])
    create index(:chore_category_tags, [:tag_id])

    create table(:chore_events) do
      add :team_id, references(:teams), null: false
      add :chore_category_id, references(:chore_categories), null: false
      add :d4h_activity_id, :bigint
      add :needs_send, :boolean, default: false, null: false
      add :sent_at, :utc_datetime_usec
      add :send_note, :text
      add :month, :date

      timestamps(type: :utc_datetime_usec)
    end

    create index(:chore_events, [:team_id])

    create table(:custom_fields) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_custom_field_id, :bigint, null: false
      add :target, :text, null: false
      add :title, :text, null: false
      add :field_type, :text, null: false
      add :required, :boolean, default: false, null: false
      add :restricted, :boolean, default: false, null: false
      add :member_privacy, :text
      add :hint, :text
      add :value_units, :text
      add :ordering, :integer, default: 0, null: false
      add :owner_type, :text
      add :owner_id, :bigint
      add :archived_at, :utc_datetime
      add :options, :map, default: fragment("'[]'::jsonb"), null: false
      add :bundle_id, references(:custom_field_bundles, on_delete: :nilify_all)
      add :d4h_created_at, :utc_datetime
      add :searchable, :boolean, default: false, null: false
      add :frozen, :boolean, default: false, null: false
      add :filled_by, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:custom_fields, [:team_id, :d4h_custom_field_id])
    create index(:custom_fields, [:bundle_id])

    create table(:demo_teams) do
      add :kind, :text, null: false
      add :name, :text
      add :user_id, references(:users, on_delete: :nilify_all)
      add :team_id, references(:teams, on_delete: :delete_all)
      add :expires_at, :utc_datetime, null: false
      add :seen_at, :utc_datetime
      add :outbox_seen_at, :utc_datetime_usec
      add :second_team_id, references(:teams, on_delete: :nilify_all)
      add :organization_id, references(:organizations, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:demo_teams, [:team_id])
    create index(:demo_teams, [:user_id])
    create unique_index(:demo_teams, [:second_team_id])

    create table(:endorsement_includes) do
      add :endorsement_id, references(:endorsements, on_delete: :delete_all), null: false
      add :included_endorsement_id, references(:endorsements, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:endorsement_includes, [:endorsement_id, :included_endorsement_id],
             name: :endorsement_includes_pair_index
           )

    create index(:endorsement_includes, [:included_endorsement_id])

    create table(:endorsement_qualifications) do
      add :endorsement_id, references(:endorsements, on_delete: :delete_all), null: false
      add :d4h_qualification_id, :bigint, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:endorsement_qualifications, [:endorsement_id, :d4h_qualification_id],
             name: :endorsement_qualifications_pair_index
           )

    create table(:equipment_items) do
      add :team_id, references(:teams), null: false
      add :d4h_equipment_id, :bigint, null: false
      add :title, :text, null: false
      add :item_type, :text, null: false
      add :kind, :text
      add :status, :text, null: false
      add :barcode, :text
      add :serial, :text
      add :d4h_location_id, :bigint
      add :location_title, :text
      add :d4h_container_id, :bigint
      add :member_id, references(:members, on_delete: :nilify_all)
      add :expires_at, :utc_datetime
      add :custom_values, :map
      add :cost_per_km_cents, :integer
      add :cost_per_hour_cents, :integer
      add :cost_per_use_cents, :integer
      add :brand, :text
      add :model, :text
      add :d4h_brand_id, :bigint
      add :d4h_model_id, :bigint
      add :d4h_kind_id, :bigint
      add :notes, :text
      add :retired_at, :utc_datetime
      add :d4h_retired_reason_id, :bigint

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_items, [:team_id, :d4h_equipment_id])
    create index(:equipment_items, [:team_id, :member_id])
    create index(:equipment_items, [:team_id, :d4h_container_id])

    create table(:events) do
      add :kind, :text, null: false
      add :team_id, references(:teams, on_delete: :delete_all)
      add :user_id, references(:users, on_delete: :nilify_all)
      add :ip, :text
      add :user_agent, :text
      add :duration_ms, :bigint
      add :data, :map, default: fragment("'{}'::jsonb"), null: false
      add :occurred_at, :utc_datetime_usec, null: false
      add :who, :text
      add :ip_key, :text
      add :email_or_phone, :text
    end

    create index(:events, [:kind, :occurred_at])
    create index(:events, [:team_id, :occurred_at])
    create index(:events, [:occurred_at])
    create index(:events, [:kind, :who, :occurred_at])
    create index(:events, [:kind, :ip_key, :occurred_at])

    create table(:form_answers) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :activity_id, references(:activities, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :row, :text, default: "", null: false
      add :value, :text, null: false
      add :user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:form_answers, [:activity_id, :name, :row])
    create index(:form_answers, [:team_id, :name, :updated_at])

    create table(:forms) do
      add :organization_id, references(:organizations, on_delete: :delete_all)
      add :team_id, references(:teams, on_delete: :delete_all)
      add :name, :text, null: false
      add :about, :text
      add :text, :text, null: false
      add :page_sha256, :text
      add :version, :integer, default: 1, null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :state, :text, default: "off", null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:forms, [:organization_id, :name])
    create unique_index(:forms, [:team_id, :name])

    create constraint(:forms, :forms_one_owner,
             check: "(organization_id IS NULL) <> (team_id IS NULL)"
           )

    create table(:group_members) do
      add :group_id, references(:groups), null: false
      add :member_id, references(:members), null: false
      add :d4h_group_membership_id, :bigint, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:group_members, [:group_id, :member_id])

    create table(:group_membership_changes) do
      add :team_id, references(:teams), null: false
      add :d4h_group_id, :bigint, null: false
      add :member_id, references(:members), null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :action, :text, null: false
      add :reason, :text
      add :error, :text
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:group_membership_changes, [:team_id, :d4h_group_id, :inserted_at])

    create table(:group_rule_references) do
      add :group_rule_id, references(:group_rules, on_delete: :delete_all), null: false
      add :endorsement_id, references(:endorsements, on_delete: :delete_all)
      add :d4h_group_id, :bigint
      add :standing, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:group_rule_references, [:group_rule_id, :endorsement_id])
    create unique_index(:group_rule_references, [:group_rule_id, :d4h_group_id])
    create index(:group_rule_references, [:endorsement_id])
    create unique_index(:group_rule_references, [:group_rule_id, :standing])

    create constraint(:group_rule_references, :one_reference,
             check: "num_nonnulls(endorsement_id, d4h_group_id, standing) = 1"
           )

    create table(:home_coordinates) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :address, :text
      add :coordinate, :text

      timestamps(type: :utc_datetime)
    end

    create unique_index(:home_coordinates, [:member_id])
    create index(:home_coordinates, [:team_id])

    create table(:member_away_periods) do
      add :team_id, references(:teams), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :starts_on, :date, null: false
      add :ends_on, :date, null: false
      add :reason, :text, null: false
      add :created_by_user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    create index(:member_away_periods, [:team_id, :member_id])

    create table(:member_cards) do
      add :team_id, references(:teams), null: false
      add :member_id, references(:members), null: false
      add :code, :text, null: false
      add :revoked_at, :utc_datetime_usec
      add :authentication_token, :text
      add :pass_fingerprint, :text
      add :pass_updated_at, :utc_datetime_usec
      add :serial_number, :text
      add :google_pass_fingerprint, :text
      add :pass_fetched_at, :utc_datetime_usec
      add :in_wallet_at, :utc_datetime_usec
      add :email_status, :text
      add :emailed_at, :utc_datetime_usec
      add :expires_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:member_cards, [:code])
    create index(:member_cards, [:team_id, :member_id])
    create index(:member_cards, [:serial_number])

    create table(:member_check_ins) do
      add :team_id, references(:teams), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :checked_in_on, :date, null: false
      add :note, :text
      add :user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    create index(:member_check_ins, [:team_id, :member_id, :checked_in_on])

    create table(:member_photos) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :status, :text, default: "waiting", null: false
      add :width, :integer, null: false
      add :height, :integer, null: false
      add :turns, :integer, default: 0, null: false
      add :x, :float, default: 0.5, null: false
      add :y, :float, default: 0.5, null: false
      add :side, :float, default: 1.0, null: false
      add :decline_message, :text
      add :decided_by_user_id, references(:users, on_delete: :nilify_all)
      add :decided_at, :utc_datetime_usec
      add :clean_up, :boolean, default: false, null: false
      add :cleaned_width, :integer
      add :cleaned_height, :integer
      add :files_token, :text

      timestamps(type: :utc_datetime_usec)
    end

    create index(:member_photos, [:team_id, :status])
    create index(:member_photos, [:member_id])

    create table(:member_qualification_awards) do
      add :member_id, references(:members), null: false
      add :qualification_id, references(:qualifications), null: false
      add :d4h_award_id, :bigint, null: false
      add :starts_at, :utc_datetime
      add :ends_at, :utc_datetime
      add :d4h_document_id, :bigint

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:member_qualification_awards, [:member_id, :d4h_award_id])

    create table(:member_standing_changes) do
      add :team_id, references(:teams), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :action, :text, null: false
      add :details, :map, default: fragment("'{}'::jsonb"), null: false
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:member_standing_changes, [:team_id, :member_id, :inserted_at])

    create table(:no_shows) do
      add :team_id, references(:teams), null: false
      add :activity_id, references(:activities), null: false
      add :member_id, references(:members), null: false
      add :followed_up_at, :utc_datetime_usec
      add :followed_up_by_user_id, references(:users, on_delete: :nilify_all)
      add :note, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:no_shows, [:activity_id, :member_id])

    create table(:organization_admins) do
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :email, :text, null: false
      add :reason, :text
      add :added_by_user_id, references(:users, on_delete: :nilify_all)
      add :last_seen_at, :utc_datetime

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:organization_admins, [:organization_id, :email])
    create index(:organization_admins, [:email])

    create table(:outbox_attachments) do
      add :outbox_message_id, references(:outbox_messages, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :filename, :text, null: false
      add :content_type, :text, null: false
      add :data, :binary, null: false
    end

    create index(:outbox_attachments, [:outbox_message_id, :position])

    create table(:photo_asks) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :asked_by_user_id, references(:users, on_delete: :nilify_all)
      add :message, :text
      add :asked_at, :utc_datetime_usec, null: false
      add :closed_at, :utc_datetime_usec
      add :email_status, :text, default: "queued", null: false
      add :declined, :boolean, default: false, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:photo_asks, [:team_id])
    create unique_index(:photo_asks, [:member_id], where: "closed_at IS NULL")

    create table(:reminders) do
      add :team_id, references(:teams), null: false
      add :activity_id, references(:activities, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :sent_by_user_id, references(:users, on_delete: :nilify_all)
      add :sent_at, :utc_datetime_usec, null: false
      add :status, :text, null: false
      add :error, :text
      add :message, :text

      timestamps(type: :utc_datetime_usec)
    end

    create index(:reminders, [:team_id])
    create index(:reminders, [:member_id])

    create table(:reports) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :about, :text
      add :query, :text, null: false
      add :values, :map, default: fragment("'{}'::jsonb"), null: false
      add :created_by_user_id, references(:users, on_delete: :nilify_all)
      add :agent, :text
      add :deleted_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:reports, [:team_id])
    create index(:reports, [:created_by_user_id])

    create table(:team_notification_members) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :kind, :text, null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:team_notification_members, [:team_id, :kind, :member_id])
    create index(:team_notification_members, [:member_id])

    create table(:template_groups) do
      add :template_id, references(:templates, on_delete: :delete_all), null: false
      add :group_id, references(:groups, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:template_groups, [:template_id, :group_id])
    create index(:template_groups, [:group_id])

    create table(:template_tags) do
      add :template_id, references(:templates, on_delete: :delete_all), null: false
      add :tag_id, references(:tags, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:template_tags, [:template_id, :tag_id])
    create index(:template_tags, [:tag_id])

    create table(:trips) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :activity_id, references(:activities, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :d4h_attendance_id, :bigint, null: false
      add :travel, :text, null: false
      add :km, :integer, null: false
      add :set_by_user_id, references(:users, on_delete: :nilify_all)
      add :checked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:trips, [:activity_id, :d4h_attendance_id])
    create index(:trips, [:team_id])
    create index(:trips, [:member_id])
    create index(:trips, [:set_by_user_id])
    create index(:trips, [:member_id, :checked_at])

    create table(:user_passkeys) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :credential_id, :binary, null: false
      add :public_key, :binary, null: false
      add :sign_count, :integer, default: 0, null: false
      add :aaguid, :text
      add :name, :text, null: false
      add :added_with, :text
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_passkeys, [:credential_id])
    create index(:user_passkeys, [:user_id])

    create table(:users_tokens) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :token, :binary, null: false
      add :context, :text, null: false
      add :sent_to, :text
      add :inserted_at, :naive_datetime, null: false
      add :failed_attempts, :integer, default: 0, null: false
    end

    create index(:users_tokens, [:user_id])
    create unique_index(:users_tokens, [:context, :token])

    create table(:ai_drafts) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :team_id, references(:teams, on_delete: :delete_all)
      add :organization_id, references(:organizations, on_delete: :delete_all)
      add :kind, :text, null: false
      add :report_id, references(:reports, on_delete: :delete_all)
      add :form_id, references(:forms, on_delete: :delete_all)
      add :fields, :map, null: false
      add :asks, :map, null: false
      add :files_token, :text
      add :pages, :map, null: false
      add :discarded_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:ai_drafts, [:user_id, :form_id],
             where: "form_id IS NOT NULL AND discarded_at IS NULL"
           )

    create unique_index(:ai_drafts, [:user_id, :report_id],
             where: "report_id IS NOT NULL AND discarded_at IS NULL"
           )

    create unique_index(:ai_drafts, [:user_id, :team_id],
             name: :ai_drafts_new_report_index,
             where: "kind = 'report' AND report_id IS NULL AND discarded_at IS NULL"
           )

    create index(:ai_drafts, [:updated_at])

    create table(:certificates) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :qualification_id, references(:qualifications, on_delete: :nilify_all)
      add :starts_on, :date, null: false
      add :ends_on, :date
      add :status, :text, default: "waiting", null: false
      add :file_name, :text, null: false
      add :content_type, :text, null: false
      add :file_size, :integer, null: false
      add :decline_reason, :text
      add :decided_by_user_id, references(:users, on_delete: :nilify_all)
      add :decided_at, :utc_datetime_usec
      add :change_set_id, references(:change_sets, on_delete: :nilify_all)
      add :d4h_award_id, :bigint
      add :d4h_document_id, :bigint
      add :note, :text

      timestamps(type: :utc_datetime_usec)
    end

    create index(:certificates, [:team_id, :status])
    create index(:certificates, [:member_id])

    create table(:change_set_rows) do
      add :change_set_id, references(:change_sets, on_delete: :delete_all), null: false
      add :team_id, references(:teams), null: false
      add :member_id, references(:members)
      add :action, :text, null: false
      add :d4h_record_id, :bigint
      add :old_value, :map
      add :new_value, :map, null: false
      add :reason, :text
      add :status, :text, null: false
      add :error, :text
      add :applied_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:change_set_rows, [:change_set_id])
    create index(:change_set_rows, [:team_id, :member_id])

    create table(:checklist_items) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :checklist_id, references(:checklists, on_delete: :delete_all), null: false
      add :equipment_item_id, references(:equipment_items, on_delete: :delete_all), null: false
    end

    create unique_index(:checklist_items, [:checklist_id, :equipment_item_id])
    create index(:checklist_items, [:equipment_item_id])
    create index(:checklist_items, [:team_id])

    create table(:chores) do
      add :team_id, references(:teams), null: false
      add :member_id, references(:members), null: false
      add :chore_category_id, references(:chore_categories), null: false
      add :date, :date, null: false
      add :minutes, :integer, null: false
      add :description, :text, null: false
      add :status, :text, default: "waiting", null: false
      add :decided_by_user_id, references(:users, on_delete: :nilify_all)
      add :decided_at, :utc_datetime_usec
      add :decline_reason, :text
      add :chore_event_id, references(:chore_events, on_delete: :nilify_all)
      add :logged_together_id, :text
      add :logged_by_member_id, references(:members, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    create index(:chores, [:team_id, :status])
    create index(:chores, [:member_id, :date])
    create index(:chores, [:chore_category_id])
    create index(:chores, [:chore_event_id])
    create index(:chores, [:team_id, :logged_together_id])
    create index(:chores, [:logged_by_member_id])

    create table(:d4h_changes) do
      add :team_id, references(:teams), null: false
      add :member_id, references(:members)
      add :activity_id, references(:activities)
      add :qualification_id, references(:qualifications, on_delete: :nilify_all)
      add :group_id, references(:groups, on_delete: :nilify_all)
      add :record_kind, :text, null: false
      add :action, :text, null: false
      add :d4h_record_id, :bigint
      add :label, :text
      add :fields, :map, default: fragment("'[]'::jsonb"), null: false
      add :old_value, :map
      add :new_value, :map
      add :seen_after, :utc_datetime_usec
      add :seen_at, :utc_datetime_usec, null: false
      add :equipment_item_id, references(:equipment_items, on_delete: :delete_all)
    end

    create index(:d4h_changes, [:team_id, :member_id, :seen_at])
    create index(:d4h_changes, [:team_id, :activity_id, :seen_at])
    create index(:d4h_changes, [:seen_at])
    create index(:d4h_changes, [:team_id, :equipment_item_id, :seen_at])

    create table(:equipment_usages) do
      add :team_id, references(:teams), null: false
      add :activity_id, references(:activities), null: false
      add :equipment_item_id, references(:equipment_items, on_delete: :delete_all), null: false
      add :d4h_equipment_usage_id, :bigint, null: false
      add :minutes, :integer
      add :distance, :integer
      add :used, :integer

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_usages, [:team_id, :d4h_equipment_usage_id])
    create index(:equipment_usages, [:activity_id])
    create index(:equipment_usages, [:equipment_item_id])

    create table(:form_pages) do
      add :form_id, references(:forms, on_delete: :delete_all), null: false
      add :bytes, :binary, null: false
    end

    create unique_index(:form_pages, [:form_id])

    create table(:pass_registrations) do
      add :member_card_id, references(:member_cards, on_delete: :delete_all), null: false
      add :device_library_identifier, :text, null: false
      add :push_token, :text, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:pass_registrations, [:member_card_id, :device_library_identifier],
             name: :pass_registrations_card_and_device_index
           )

    create index(:pass_registrations, [:device_library_identifier])

    create table(:published_pdfs) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :subject, :text, null: false
      add :code, :text, null: false
      add :member_id, references(:members, on_delete: :delete_all)
      add :year, :integer
      add :activity_id, references(:activities, on_delete: :delete_all)
      add :form_id, references(:forms, on_delete: :nilify_all)
      add :form_version, :integer
      add :user_id, references(:users, on_delete: :nilify_all)
      add :replaced_by_id, references(:published_pdfs, on_delete: :nilify_all)
      add :withdrawn_at, :utc_datetime_usec
      add :withdrawn_by_id, references(:users, on_delete: :nilify_all)
      add :title, :text, null: false
      add :filename, :text, null: false
      add :byte_size, :integer, null: false
      add :sha256, :text
      add :keep, :map, default: fragment("'{}'::jsonb"), null: false
      add :answers, :map, default: fragment("'{}'::jsonb"), null: false
      add :shows, :map, default: fragment("'[]'::jsonb"), null: false
      add :email_status, :text
      add :inserted_at, :utc_datetime_usec, null: false
      add :emailed_at, :utc_datetime_usec
      add :signed_by, :text
      add :signed_for, :text
    end

    create unique_index(:published_pdfs, [:code])

    create unique_index(:published_pdfs, [:team_id, :name, :subject],
             name: :published_pdfs_current_index,
             where: "replaced_by_id IS NULL AND withdrawn_at IS NULL"
           )

    create index(:published_pdfs, [:member_id])
    create index(:published_pdfs, [:activity_id])
    create index(:published_pdfs, [:form_id])
    create index(:published_pdfs, [:replaced_by_id])

    create table(:record_files) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :activity_id, references(:activities, on_delete: :delete_all)
      add :equipment_item_id, references(:equipment_items, on_delete: :delete_all)
      add :equipment_model_id, references(:equipment_models, on_delete: :delete_all)
      add :name, :text, null: false
      add :kind, :text, null: false
      add :content_type, :text, null: false
      add :size, :integer, null: false
      add :pages, :integer
      add :width, :integer
      add :height, :integer
      add :preview, :boolean, default: false, null: false
      add :file_token, :text, null: false
      add :admins_only, :boolean, default: false, null: false
      add :member_id, references(:members, on_delete: :nilify_all)
      add :added_by_user_id, references(:users, on_delete: :nilify_all)
      add :d4h_document_id, :bigint
      add :checking, :boolean, default: false, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:record_files, [:team_id, :activity_id])
    create index(:record_files, [:team_id, :equipment_item_id])
    create index(:record_files, [:team_id, :equipment_model_id])

    create constraint(:record_files, :record_files_one_record,
             check: "num_nonnulls(activity_id, equipment_item_id, equipment_model_id) = 1"
           )

    create table(:report_versions) do
      add :report_id, references(:reports, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :about, :text
      add :query, :text, null: false
      add :change, :text
      add :user_id, references(:users, on_delete: :nilify_all)
      add :agent, :text
      add :inserted_at, :utc_datetime, null: false
    end

    create index(:report_versions, [:report_id])
    create index(:report_versions, [:user_id])

    create table(:safety_reports) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_safety_report_id, :bigint
      add :status, :text, default: "waiting", null: false
      add :activity_id, references(:activities, on_delete: :nilify_all)
      add :d4h_category_id, :bigint
      add :d4h_severity_id, :bigint
      add :starts_at, :utc_datetime
      add :address, :text
      add :coordinate, :text
      add :description, :text
      add :cause, :text
      add :measures, :text
      add :custom_values, :map, default: fragment("'{}'::jsonb"), null: false
      add :member_id, references(:members, on_delete: :nilify_all)
      add :decided_by_user_id, references(:users, on_delete: :nilify_all)
      add :decided_at, :utc_datetime_usec
      add :decline_reason, :text
      add :change_set_id, references(:change_sets, on_delete: :nilify_all)
      add :files_token, :text
      add :documents, :map, default: fragment("'[]'::jsonb"), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:safety_reports, [:team_id, :d4h_safety_report_id])
    create index(:safety_reports, [:activity_id])
    create index(:safety_reports, [:member_id])

    create table(:sign_requests) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :activity_id, references(:activities, on_delete: :delete_all), null: false
      add :form_id, references(:forms, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :asked_by_id, references(:users, on_delete: :nilify_all)
      add :title, :text, null: false
      add :asked_at, :utc_datetime, null: false
      add :ended_at, :utc_datetime
      add :ended_why, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:sign_requests, [:activity_id, :form_id],
             name: :sign_requests_open_index,
             where: "ended_at IS NULL"
           )

    create index(:sign_requests, [:team_id])
    create index(:sign_requests, [:member_id])
    create index(:sign_requests, [:form_id])

    create table(:template_items) do
      add :template_id, references(:templates, on_delete: :delete_all), null: false
      add :equipment_item_id, references(:equipment_items, on_delete: :delete_all), null: false
      add :minutes, :integer, default: 0, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:template_items, [:template_id, :equipment_item_id])

    create table(:certificate_files) do
      add :certificate_id, references(:certificates, on_delete: :delete_all), null: false
      add :bytes, :binary, null: false
    end

    create unique_index(:certificate_files, [:certificate_id])

    create table(:checks) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :equipment_item_id, references(:equipment_items, on_delete: :delete_all), null: false
      add :checklist_id, references(:checklists, on_delete: :nilify_all)
      add :member_id, references(:members, on_delete: :nilify_all)
      add :checklist_name, :text, null: false
      add :readings, :map, null: false
      add :change_set_row_id, references(:change_set_rows, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    create index(:checks, [:equipment_item_id, :inserted_at])
    create index(:checks, [:checklist_id])
    create index(:checks, [:member_id])
    create index(:checks, [:team_id])
    create index(:checks, [:change_set_row_id])

    create table(:published_pdf_files) do
      add :published_pdf_id, references(:published_pdfs, on_delete: :delete_all), null: false
      add :bytes, :binary, null: false
    end

    create unique_index(:published_pdf_files, [:published_pdf_id])

    create table(:safety_report_files) do
      add :safety_report_id, references(:safety_reports, on_delete: :delete_all), null: false
      add :file, :text, null: false
      add :file_name, :text, null: false
      add :content_type, :text, null: false
      add :file_size, :integer, null: false
      add :d4h_document_id, :bigint

      timestamps(type: :utc_datetime_usec)
    end

    create index(:safety_report_files, [:safety_report_id])

    create table(:equipment_problems) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :equipment_item_id, references(:equipment_items, on_delete: :delete_all), null: false
      add :check_id, references(:checks, on_delete: :delete_all), null: false
      add :line_text, :text, null: false
      add :line_key, :text, null: false
      add :note, :text, null: false
      add :closed_at, :utc_datetime_usec
      add :closed_as, :text
      add :closed_by_user_id, references(:users, on_delete: :nilify_all)
      add :missing_item_id, references(:equipment_items, on_delete: :delete_all)

      timestamps(type: :utc_datetime_usec)
    end

    create index(:equipment_problems, [:check_id])
    create index(:equipment_problems, [:team_id])
    create index(:equipment_problems, [:closed_by_user_id])

    create unique_index(:equipment_problems, [:equipment_item_id, :line_key],
             name: :equipment_problems_open_line_index,
             where: "closed_at IS NULL AND missing_item_id IS NULL"
           )

    create unique_index(:equipment_problems, [:equipment_item_id, :missing_item_id],
             name: :equipment_problems_open_missing_index,
             where: "closed_at IS NULL AND missing_item_id IS NOT NULL"
           )

    create index(:equipment_problems, [:missing_item_id])

    create table(:check_answers) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :check_id, references(:checks, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :heading, :boolean, default: false, null: false
      add :text, :text, null: false
      add :answer, :text
      add :note, :text
      add :out_of_service, :boolean, default: false, null: false
      add :equipment_problem_id, references(:equipment_problems, on_delete: :nilify_all)
      add :contents_item_id, references(:equipment_items, on_delete: :nilify_all)
    end

    create index(:check_answers, [:check_id, :position])
    create index(:check_answers, [:equipment_problem_id])
    create index(:check_answers, [:team_id])
    create index(:check_answers, [:contents_item_id])

    # Delete team, Restore team and the sample database empty or fill tables in any order,
    # so they check foreign keys at the end of the transaction. Migrations have no option
    # for it. App.SchemaTest fails on a later foreign key that isn't deferrable.
    execute(
      """
      DO $$
      DECLARE fk record;
      BEGIN
        FOR fk IN
          SELECT conrelid::regclass AS tbl, conname FROM pg_constraint
          WHERE contype = 'f' AND connamespace = current_schema()::regnamespace
        LOOP
          EXECUTE format('ALTER TABLE %s ALTER CONSTRAINT %I DEFERRABLE INITIALLY IMMEDIATE', fk.tbl, fk.conname);
        END LOOP;
      END $$
      """,
      ""
    )
  end
end
