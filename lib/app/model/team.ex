defmodule App.Model.Team do
  use App, :model

  import Service.Email, only: [normalized_email: 1]

  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.Field.EncryptedString
  alias App.Field.TrimmedString
  alias App.Model.Activity
  alias App.Model.D4HAccess
  alias App.Model.DemoTeam
  alias App.Model.Member
  alias App.Model.Organization
  alias App.Model.Team
  alias App.Repo
  alias App.Validate

  # Paths name a team by its subdomain: ~p"/teams/#{team}/members".
  @derive {Phoenix.Param, key: :subdomain}
  schema "teams" do
    # Three names, one for each amount of room (#738): `name` on most pages,
    # `legal_name` on tax credit letters and the back of ID cards, `abbreviated_name` in
    # texts. Advice limits are in name_advice/1; saving only fails over the maximums.
    field :name, TrimmedString
    field :legal_name, TrimmedString
    field :abbreviated_name, TrimmedString
    field :subdomain, :string
    field :d4h_team_id, :integer
    field :d4h_api_host, :string
    field :mailing_address, TrimmedString
    # Apart from the mailing address, for a form that asks for each on its own line, such
    # as EMCR's Expense reimbursement request (#950).
    field :city, TrimmedString
    field :postal_code, TrimmedString
    field :authorized_by_name, TrimmedString
    field :authorized_by_title, TrimmedString
    field :authorized_by_phone, TrimmedString, redact: true
    field :authorized_by_email, TrimmedString, redact: true
    field :lat, :float
    field :lng, :float
    field :timezone, :string
    # The team's own custom field values (#1056 step 5): D4H field id, as a string, to a
    # string or a list of option ids, as on a member. Nil until the first copy.
    field :custom_values, :map, redact: true
    field :d4h_access_key, EncryptedString, redact: true
    field :d4h_access_key_saved_at, :utc_datetime_usec
    field :d4h_access_key_owner, :string
    field :d4h_access_key_member_id, :integer
    # What D4H lets the key do (#727): whoami's rights map, App.Model.D4HAccess.
    field :d4h_permissions, :map
    field :d4h_permissions_checked_at, :utc_datetime_usec
    # The Access key tab takes a replacement key here, so the saved key never
    # goes back to the page.
    field :new_d4h_access_key, TrimmedString, virtual: true, redact: true
    field :d4h_refresh_result, :string
    field :d4h_refreshed_at, :utc_datetime_usec
    # When the logo at logo_key/1 in the file store last changed, or nil for none. Its URL
    # carries it (Web.TeamController.logo_url/2), so a new logo shows at once. Set only by
    # RefreshD4HData.save_logo/3.
    field :logo_at, :utc_datetime_usec
    # The sync every 10 minutes (#163). The state holds each D4H list's last total and
    # newest change, and how long syncs have been failing. App.Operation.SyncD4HChanges.
    field :d4h_synced_at, :utc_datetime_usec
    field :d4h_sync_state, :map
    # The team keeps its own forms (#1083). Set only by App.Operation.SetTeamForms, from
    # the team's admin page.
    field :forms_enabled, :boolean, default: false
    # The team's features: member logins (#156), and on a team with them on, chores
    # (#341) and members sending certificates (#493). Set only by
    # App.Operation.SetTeamFeature from team settings' Features tab.
    field :member_logins, :boolean, default: false
    field :chores_enabled, :boolean, default: false
    field :certificates_enabled, :boolean, default: false
    # Whether members get their own membership letter (#1260), which carries the signer's
    # name unchecked. It needs member logins and ID cards on too
    # (App.Model.MembershipLetter.refusal/3). Set by App.Operation.SetTeamFeature.
    field :membership_letters_enabled, :boolean, default: false
    # Whether the team may issue ID cards. Set only by App.Operation.SetTeamIdCards, which
    # checks who acts: a card verifies on SAR Duty's verify site, and anyone can sign up a
    # team on SAR Duty Records.
    field :id_cards_enabled, :boolean, default: false
    # Every member gets a card (#893): while on, each member in good standing without a
    # card gets one, at once and then at each refresh. Set only by
    # App.Operation.IssueEveryMemberCard; turning ID cards off turns it off too.
    field :every_member_card, :boolean, default: false
    # The whiteboard (#515): whether the team turned it on, set by
    # App.Operation.SetTeamFeature, and whether D4H answers for it, false while D4H
    # answers 403 with its module off. Set only by the whiteboard's read.
    field :whiteboard_enabled, :boolean, default: false
    field :d4h_whiteboard, :boolean, default: true
    # Safety reports (#841): whether the team turned them on, set by
    # App.Operation.SetTeamFeature, and whether D4H answers for its Health and Safety
    # module, false while it answers 403. Set only by the reports' read.
    field :safety_reports_enabled, :boolean, default: false
    field :d4h_safety_reports, :boolean, default: true
    # On call (#1267). `d4h_on_call` is nil until D4H answers.
    field :on_call_enabled, :boolean, default: false
    field :d4h_on_call, :boolean
    # Travel (#230): the Travel tab, Your travel, and the Dashboard's travel to-do, on
    # incidents only (App.Model.Activity.travel?/2). Set by App.Operation.SetTeamFeature.
    field :travel_enabled, :boolean, default: false
    # Member photos (#1028): members add their own photo, a team admin checks it, and a
    # team admin asks a member for one. It needs no member logins. Set by
    # App.Operation.SetTeamFeature.
    field :member_photos_enabled, :boolean, default: false
    # Files (#1184): photos and documents on an activity. Set by
    # App.Operation.SetTeamFeature.
    field :files_enabled, :boolean, default: false
    # Checklists (#407): checks run on a phone from a sticker on each item. Set by
    # App.Operation.SetTeamFeature.
    field :checklists_enabled, :boolean, default: false
    # The hours tags the team's organization leaves blank (#323); see
    # App.Model.Activity.hours_tags/1. Set on the team's hours tags settings page.
    field :primary_hours_tag, TrimmedString
    field :secondary_hours_tag, TrimmedString
    field :other_hours_tag, TrimmedString
    # Needs attention lists current members with no attendance in this many days (#247).
    # Nil turns it off. Set on the General settings page.
    field :not_seen_days, :integer, default: 90
    # The attendance check watches one group (nil for all members) and these standings (#366).
    field :watch_d4h_group_id, :integer
    field :watch_standings, {:array, :string}, default: ["active"]
    # The D4H group whose current members are Retiring (#514), nil for none.
    field :retiring_d4h_group_id, :integer
    # Set by an admin on the organization's page, never cast from a form.
    belongs_to :organization, Organization
    timestamps(type: :utc_datetime_usec)
  end

  # /orgs/:slug/teams/new is Add a team (#512), so a team named "new" would be hidden.
  @reserved_subdomains ~w(new)

  def build_new_changeset(params \\ %{}), do: build_changeset(%Team{}, params)

  @hours_tag_fields [:primary_hours_tag, :secondary_hours_tag, :other_hours_tag]

  @doc """
  The team's own hours tags (#323). Only the kinds its organization leaves blank are
  cast; `organization_tags` is Activity.organization_hours_tags/1.
  """
  def build_hours_tags_changeset(data, organization_tags, params \\ %{}) do
    fields =
      for kind <- [:primary, :secondary, :other],
          is_nil(organization_tags[kind]),
          do: Activity.hours_tag_field(kind)

    changeset =
      Enum.reduce(
        @hours_tag_fields,
        cast(data, params, fields),
        &validate_length(&2, &1, max: 100)
      )

    case changeset |> hours_tags(organization_tags) |> Activity.repeated_hours_tag() do
      nil -> changeset
      {kind, text} -> add_error(changeset, Activity.hours_tag_field(kind), text)
    end
  end

  # The tags the change would give the team: its organization's, then its own.
  defp hours_tags(changeset, organization_tags) do
    changeset
    |> apply_changes()
    |> Map.merge(%{organization: nil, organization_id: nil})
    |> Activity.hours_tags()
    |> Map.merge(organization_tags, fn _kind, tag, org_tag -> org_tag || tag end)
  end

  @not_seen_days [30, 60, 90, 180, 365]

  @doc "The time frames `not_seen_days` takes, in days."
  def not_seen_days, do: @not_seen_days

  @doc "The choices for `not_seen_days`, as select options. 0 is off, saved as nil."
  def not_seen_days_kinds do
    [{"Off", 0}] ++
      Enum.map(@not_seen_days, fn
        365 -> {"1 year", 365}
        days -> {Service.Format.days(days), days}
      end)
  end

  @doc """
  The team's PubSub topic (#1183), for its open pages: `{:activity_changed, activity_id}`
  when SAR Duty changed an activity's copy (Activity.changed/1), `{:item_files_changed,
  item_id, model_id}` when an item's or a model's files changed (RecordFile.changed/1),
  `{:synced, lists}` when
  the D4H sync copied changes to those lists (synced/2), `{:team_refreshed, team_id}` at
  each step of a refresh and when a sync changed something (refreshed/1), and
  `:to_do_changed` when SAR Duty changed what Needs attention or For you to do counts
  (to_do_changed/1).
  """
  def topic(team_id), do: "team:#{team_id}"

  @doc "Tells the team's open pages that the sync copied changes to these D4H `lists`."
  def synced(team_id, lists),
    do: Phoenix.PubSub.broadcast(App.PubSub, topic(team_id), {:synced, lists})

  @doc """
  Tells the team's open pages, and Adminland's on `"team_refresh"`, which follow every
  team, that its refresh or sync moved on. They
  read the team again: it holds its access key, which no message may.
  """
  def refreshed(%Team{} = team) do
    Phoenix.PubSub.broadcast(App.PubSub, topic(team.id), {:team_refreshed, team.id})
    Phoenix.PubSub.broadcast(App.PubSub, "team_refresh", {:team_refreshed, team.id})
  end

  @doc """
  Tells the team's other open pages that SAR Duty changed something the Dashboard counts
  and no activity's change covers (#1183): a chore, a certificate, a safety report, a
  member photo, or a snooze. Never the process that made the change, as Activity.changed/1.

  With a `result`, tells them only on `:ok` or `{:ok, _}`, and returns it.
  """
  def to_do_changed(team_id),
    do: Phoenix.PubSub.broadcast_from(App.PubSub, self(), topic(team_id), :to_do_changed)

  def to_do_changed(result, team_id) do
    if result == :ok or match?({:ok, _}, result), do: to_do_changed(team_id)
    result
  end

  @doc "Whether the team has a Retiring group (#514)."
  def retiring?(%Team{retiring_d4h_group_id: id}), do: id != nil

  @doc """
  The standings the attendance check can watch, as choices. Retiring only for a team
  with a Retiring group (#514).
  """
  def watch_standing_kinds(%Team{} = team) do
    Enum.reject(
      [
        {"Active", "active"},
        {"Away", "away"},
        {"Retiring", "retiring"}
      ],
      &(elem(&1, 1) == "retiring" and not retiring?(team))
    )
  end

  # Never Not a person: a bot never attends and gets no check-ins, so nothing could
  # clear it from the list (#1053).
  @watch_standings ~w(active away retiring)

  # Settings' General tab: the team's names and its address, facts about the team that
  # letters and forms print (#995). d4h_team_id and the key are not castable here.
  def build_settings_changeset(data, params \\ %{}) do
    data
    |> cast(params, [:name, :legal_name, :abbreviated_name, :mailing_address, :city, :postal_code])
    |> validate_names()
    |> Validate.address(:mailing_address)
    |> validate_length(:city, max: 100)
    |> validate_length(:postal_code, max: 20)
  end

  # Settings' Access key tab (#727). SaveTeamKey saves the key after checking it with D4H.
  def build_key_changeset(data, params \\ %{}) do
    data
    |> cast(params, [:new_d4h_access_key])
    |> validate_required(:new_d4h_access_key, message: "Paste the new key.")
    |> validate_length(:new_d4h_access_key, min: 5, max: 2000)
  end

  @legal_name_max 100
  @abbreviated_name_max 20

  defp validate_names(changeset) do
    changeset
    |> validate_required([:name, :legal_name, :abbreviated_name])
    |> Validate.name(:name)
    |> validate_length(:legal_name, max: @legal_name_max)
    |> validate_length(:abbreviated_name, max: @abbreviated_name_max)
  end

  @doc """
  The longest each name may be when saved. Sign-up cuts D4H's title to these (#738).
  """
  def name_max(:name), do: Validate.Name.max_length()
  def name_max(:legal_name), do: @legal_name_max
  def name_max(:abbreviated_name), do: @abbreviated_name_max

  @doc """
  The length a name should keep to, for the hint in team settings (#738). Longer is
  allowed: Wallet cuts a long name on an ID card's top line, by width rather than
  count, and a text has 100 characters in all, so a long abbreviated name also shows
  on Needs attention.
  """
  def name_advice(:name), do: 20
  def name_advice(:abbreviated_name), do: 10

  @doc """
  Settings' Signer tab (#995): who signs the team's tax credit letters, one line that
  letters print as their typed signature, "/s/ Alex Chen", then their title, phone, and
  email.
  """
  def build_signer_changeset(data, params \\ %{}) do
    data
    |> cast(params, [
      :authorized_by_name,
      :authorized_by_title,
      :authorized_by_phone,
      :authorized_by_email
    ])
    |> validate_length(:authorized_by_name, max: 250)
    |> validate_length(:authorized_by_title, max: 100)
    |> validate_length(:authorized_by_phone, max: 30)
    |> Validate.email(:authorized_by_email)
  end

  @doc "Settings' Members tab: the Retiring group and the attendance check (#514, #366)."
  def build_members_changeset(data, params \\ %{}) do
    data
    |> cast(drop_blank_standings(params), [
      :retiring_d4h_group_id,
      :not_seen_days,
      :watch_d4h_group_id,
      :watch_standings
    ])
    |> validate_inclusion(:not_seen_days, [0 | @not_seen_days])
    |> validate_subset(:watch_standings, @watch_standings)
    |> validate_length(:watch_standings, min: 1, message: "Select at least one standing.")
    |> not_seen_off()
  end

  # The form sends a blank first so unticking every box still sends the field.
  defp drop_blank_standings(%{"watch_standings" => standings} = params) when is_list(standings),
    do: %{params | "watch_standings" => Enum.reject(standings, &(&1 == ""))}

  defp drop_blank_standings(params), do: params

  # A blank would cast to the field's default, so the form sends 0 for off.
  defp not_seen_off(changeset) do
    if get_change(changeset, :not_seen_days) == 0,
      do: put_change(changeset, :not_seen_days, nil),
      else: changeset
  end

  def build_changeset(data, params \\ %{}) do
    data
    |> cast(params, [
      :name,
      :legal_name,
      :abbreviated_name,
      :subdomain,
      :d4h_team_id,
      :d4h_api_host,
      :d4h_access_key,
      :d4h_access_key_saved_at,
      :d4h_access_key_owner,
      :d4h_access_key_member_id,
      :d4h_permissions,
      :d4h_permissions_checked_at,
      :d4h_refresh_result,
      :d4h_refreshed_at,
      :d4h_synced_at,
      :d4h_sync_state,
      :mailing_address,
      :authorized_by_name,
      :lat,
      :lng,
      :timezone,
      :custom_values
    ])
    |> validate_required([
      :subdomain,
      :d4h_team_id,
      :d4h_api_host,
      :lat,
      :lng,
      :timezone
    ])
    |> validate_names()
    |> Validate.address(:mailing_address)
    |> validate_length(:authorized_by_name, max: 250)
    |> validate_exclusion(:subdomain, @reserved_subdomains,
      message: "This subdomain is reserved. Use another."
    )
  end

  def get_all do
    Team
    |> order_by([t], desc: t.id)
    |> preload(:organization)
    |> Repo.all()
  end

  @doc """
  Every team but Try a demo copies (#857), for the nightly runs and the sync's count: they
  come and go by the day, each for one visitor.
  """
  def get_all_real do
    Team
    |> where([t], t.id not in subquery(DemoTeam.team_ids_query()))
    |> order_by([t], desc: t.id)
    |> preload(:organization)
    |> Repo.all()
  end

  @doc """
  The teams this email manages, by name: those with a member
  App.Model.Member.managers_query/2 lets in whose email it matches.
  """
  def get_managed_by(email, now) when is_binary(email) do
    email = Service.Email.normalize(email)

    managers =
      Member
      |> where([m], normalized_email(m.email) == ^email)
      |> where([m], m.team_id not in subquery(DemoTeam.team_ids_closed_to_query(email)))
      |> Member.managers_query(now)
      |> select([m], m.team_id)

    Team |> where([t], t.id in subquery(managers)) |> order_by([t], asc: t.name) |> Repo.all()
  end

  @doc "Whether `email` passes the bar get_managed_by/2 sets for this team."
  def managed_by?(%Team{id: id}, email, now) when is_binary(email) do
    email |> get_managed_by(now) |> Enum.any?(&(&1.id == id))
  end

  @doc "Whether the team shows chores (#341): member logins and the chores setting on."
  def chores?(%Team{member_logins: logins, chores_enabled: chores}), do: logins and chores

  @doc """
  Whether members send certificates (#493): member logins and the certificates setting
  on.
  """
  def certificates?(%Team{member_logins: logins, certificates_enabled: certificates}),
    do: logins and certificates

  @doc "Whether the team shows its whiteboard (#515): turned on, and D4H answers for it."
  def whiteboard?(%Team{whiteboard_enabled: enabled, d4h_whiteboard: d4h}), do: enabled and d4h

  @doc "Whether members add their own photo (#1028): the setting alone, with or without member logins."
  def member_photos?(%Team{member_photos_enabled: enabled}), do: enabled

  @doc "Whether the team has checklists (#407): the setting alone, with or without member logins."
  def checklists?(%Team{checklists_enabled: enabled}), do: enabled

  @doc "Whether the team turned Files on (#1184): the setting alone. App.Model.RecordFile.on?/1 asks for a file store too."
  def files?(%Team{files_enabled: enabled}), do: enabled

  @doc "Whether the team shows its safety reports (#841): turned on, and D4H answers for them."
  def safety_reports?(%Team{safety_reports_enabled: enabled, d4h_safety_reports: d4h}),
    do: enabled and d4h

  @doc "Whether the team has On call (#1267): the setting alone, with or without on call in D4H."
  def on_call?(%Team{on_call_enabled: enabled}), do: enabled

  @doc """
  Whether D4H gets a copy of the team's off call times (#1267): On call is turned on, and
  D4H has on call on for the team. Never for SAR Duty Records, which D4H never answers for.
  """
  def on_call_in_d4h?(%Team{on_call_enabled: enabled, d4h_on_call: d4h} = team),
    do: enabled and d4h == true and not D4H.records?(team)

  @doc "The short name of the team's organization, else its name. Nil without one."
  def organization_name(%Team{} = team) do
    case Repo.preload(team, :organization).organization do
      nil -> nil
      organization -> organization.short_name || organization.name
    end
  end

  def get(id), do: Repo.get(Team, id)
  def get!(id), do: Repo.get!(Team, id)
  def get_by(params), do: Repo.get_by(Team, params)

  def insert!(params) do
    changeset = Team.build_new_changeset(params)
    Repo.insert!(changeset)
  end

  def update(%Team{} = record, params) do
    changeset = Team.build_changeset(record, params)
    Repo.update(changeset)
  end

  # def delete(%Team{} = record), do: Repo.delete(record)

  @doc """
  When the copy last matched D4H: the later of the last sync and the last full refresh,
  or nil.
  """
  def d4h_updated_at(%Team{d4h_synced_at: synced, d4h_refreshed_at: refreshed}) do
    [synced, refreshed] |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end)
  end

  @doc """
  How a `d4h_refresh_result` reads: `:never` refreshed, `:ok`, `:failed` (anything the
  worker writes as "Error: …"), or `:refreshing` (a stage's progress).
  """
  def refresh_state(nil), do: :never
  def refresh_state("OK"), do: :ok
  def refresh_state("Error:" <> _message), do: :failed
  def refresh_state(result) when is_binary(result), do: :refreshing

  @doc """
  Whether the team key comes from a D4H account set up for SAR Duty rather than a
  person's, judged by the member name. A person's key dies when they leave the team.
  """
  def key_owner_is_sar_duty?(%Team{d4h_access_key_owner: owner}) when is_binary(owner),
    do: String.match?(owner, ~r/sar\s*duty/i)

  def key_owner_is_sar_duty?(%Team{}), do: false

  @doc """
  The key member's D4H access level, "Owner" or "Editor", from SAR Duty's copy of
  members, or nil when it isn't known. Access key and General both say it (#727, #1076).
  """
  def key_level(%Team{d4h_access_key_member_id: nil}), do: nil

  def key_level(%Team{} = team) do
    case Repo.get_by(Member, team_id: team.id, d4h_member_id: team.d4h_access_key_member_id) do
      %Member{d4h_permission: permission} when permission in [0, 1] ->
        Member.permission_label(permission)

      _other ->
        nil
    end
  end

  @doc ~s|Who the key belongs to: "Alex Chen, an Owner in D4H", or "Not known yet".|
  def key_owner_text(%Team{d4h_access_key_owner: nil}, _level), do: "Not known yet"
  def key_owner_text(%Team{d4h_access_key_owner: owner}, nil), do: owner

  def key_owner_text(%Team{d4h_access_key_owner: owner} = team, level),
    do: "#{owner}, an #{level} in #{D4H.service_name(team)}"

  @doc ~s|Whose key it is, as General says it: "Alex Chen's key, an Owner in D4H", or nil.|
  def key_text(%Team{d4h_access_key_owner: nil}, _level), do: nil
  def key_text(%Team{d4h_access_key_owner: owner}, nil), do: "#{owner}'s key"

  def key_text(%Team{d4h_access_key_owner: owner} = team, level),
    do: "#{owner}'s key, an #{level} in #{D4H.service_name(team)}"

  @doc "Whether D4H lets the team's key do `feature`, from App.Model.D4HAccess.features/0."
  def d4h_can?(%Team{d4h_permissions: permissions}, feature),
    do: D4HAccess.can?(permissions, feature)

  @doc """
  Whether `typed` is the team's name, ignoring case and spaces at either end: the
  confirmation for deleting a team (App.Operation.DeleteTeam).
  """
  def name_matches?(%Team{name: name}, typed) when is_binary(typed),
    do: comparable_name(typed) == comparable_name(name)

  def name_matches?(_team, _typed), do: false

  defp comparable_name(name), do: name |> String.trim() |> String.downcase()

  @doc "The logo's key in the file store. Only for a team with `logo_at`."
  def logo_key(%Team{id: id}), do: FileStore.key(:teams, id, :logo, nil, "logo.png")

  @doc """
  Whether the team has its own logo, without asking the file store: pages call this as
  they load. False until the first refresh, or with no profile image in D4H.
  """
  def has_logo?(%Team{logo_at: logo_at}), do: logo_at != nil

  def put_logo_at!(%Team{} = team, logo_at),
    do: team |> change(logo_at: logo_at) |> Repo.update!()
end
