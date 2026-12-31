defmodule App.Model.Member do
  use App, :model

  import Service.Email, only: [normalized_email: 1]

  alias App.Adapter.FileStore
  alias App.Model.Attendance
  alias App.Model.DemoTeam
  alias App.Model.GroupMember
  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.MemberCheckIn
  alias App.Model.MemberQualificationAward
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Repo

  # Why email to a member does not arrive, and how Members missing details says it.
  @email_problems [
    no_such_address: "does not exist",
    spam_report: "marked as spam",
    blocked: "blocked"
  ]

  schema "members" do
    belongs_to :team, Team
    has_many :group_members, GroupMember
    has_many :groups, through: [:group_members, :group]
    has_many :member_qualification_awards, MemberQualificationAward
    has_many :qualifications, through: [:member_qualification_awards, :qualification]
    field :d4h_member_id, :integer
    field :ref_id, :string
    field :name, :string
    field :email, :string, redact: true
    field :phone, :string, redact: true
    field :address, :string, redact: true
    # Maps with "name", "relation", "primary_phone", "secondary_phone" (#423). Only team
    # admins and the member see them.
    field :primary_emergency_contact, :map, redact: true
    field :secondary_emergency_contact, :map, redact: true
    field :position, :string
    field :joined_at, :utc_datetime
    field :left_at, :utc_datetime
    # D4H's access level: 0 OWNER, 1 EDITOR, 2 MEMBER, 3 MEMBER_PLUS, 4 NO_ACCESS.
    field :d4h_permission, :integer
    field :d4h_status, :string
    # Values of the member fields the team copies (#681), by D4H field id: see
    # App.Model.CustomField. Nil until copied.
    field :custom_values, :map, redact: true
    # Set by a team admin in SAR Duty, never from D4H, so build_changeset/2 leaves it out.
    field :not_a_person, :boolean, default: false
    # Whether team admins can email reminders to reply (#444). Set by the member in SAR
    # Duty, never from D4H, so build_changeset/2 leaves it out too.
    field :invitation_reminders, :boolean, default: true
    # Whether the team's records had a photo of them at the last check, which an ID card
    # needs (#1012). Set only by App.Operation.CheckMemberPhoto and SetMemberPhoto.
    field :has_photo, :boolean, default: false
    # Why email to them does not arrive, when the mail service blocks their address for
    # good; nil while it works. Set and cleared only by App.Mailer, and cleared when the
    # email changes (docs/external-services.md#email-problems).
    field :email_problem, Ecto.Enum, values: Keyword.keys(@email_problems)
    # The photo's time: its `updatedAt` in the team's records, or when SAR Duty set or
    # removed it (#1028), or when the photo check found it removed (#110). The photo's URL
    # and its copy's key carry it, so a browser that cached the old photo loads the new
    # one. Nil until then.
    field :photo_changed_at, :utc_datetime
    timestamps(type: :utc_datetime_usec)
  end

  def build_new_changeset(params \\ %{}), do: build_changeset(%Member{}, params)

  # Rows are copies of D4H, so they take whatever D4H holds: no length or format
  # rules. A refresh that rejects one row fails for the whole team. D4H allows a member
  # with no start date, so `joined_at` may be empty (#421).
  def build_changeset(data, params \\ %{}) do
    data
    |> cast(params, [
      :id,
      :team_id,
      :d4h_member_id,
      :ref_id,
      :name,
      :email,
      :phone,
      :address,
      :primary_emergency_contact,
      :secondary_emergency_contact,
      :position,
      :joined_at,
      :left_at,
      :d4h_permission,
      :d4h_status,
      :custom_values
    ])
    |> unique_constraint([:team_id, :d4h_member_id])
    |> validate_required([:team_id, :d4h_member_id, :name])
    |> clear_email_problem_on_change()
  end

  # A new address hasn't been blocked, so its problem goes with the old one.
  defp clear_email_problem_on_change(changeset) do
    if changed?(changeset, :email),
      do: put_change(changeset, :email_problem, nil),
      else: changeset
  end

  def scope(q, team_id: team_id), do: where(q, team_id: ^team_id)

  def get_all(team_id) do
    Member
    |> where([r], r.team_id == ^team_id)
    |> order_by([r], asc: r.name)
    |> Repo.all()
  end

  @doc "The team's members' ids by D4H id, for matching what D4H sends to a member."
  def ids_by_d4h_id(team_id), do: team_id |> get_all() |> Map.new(&{&1.d4h_member_id, &1.id})

  @doc """
  The roles the team's members hold, most held first, for the Role box's suggestions. A
  role is D4H's free-text position, so these steer admins to the team's own words.
  """
  def roles(%Team{} = team) do
    Member
    |> where([m], m.team_id == ^team.id and fragment("trim(?) != ''", m.position))
    |> group_by([m], fragment("trim(?)", m.position))
    |> order_by([m], desc: count(m.id), asc_nulls_first: fragment("trim(?)", m.position))
    |> select([m], fragment("trim(?)", m.position))
    |> Repo.all()
  end

  @doc "The first word of the member's name, for a line that speaks of them."
  def first_name(%{name: name}), do: name |> String.split(" ", parts: 2) |> hd()

  @doc """
  What the member lacks that login, emailed letters, tax credit letters, and the mileage
  report need, in the order the members page shows it: `:mobile_phone`, `:email`,
  `:address` (#213). An email the mail service blocks is missing too: one that works is
  what counts.
  """
  def missing_details(%{} = member) do
    Enum.filter(
      [
        blank?(member.phone) && :mobile_phone,
        (blank?(member.email) or Map.get(member, :email_problem) != nil) && :email,
        blank?(member.address) && :address
      ],
      & &1
    )
  end

  defp blank?(value), do: value in [nil, ""]

  @doc """
  `missing_details/1` as SQL for the member whose id is `table`'s `id`: the details'
  names, such as "Mobile phone, Address", or "" for none. A report's `missing_details`
  (#784), which names what's missing and never a detail itself. A blocked email says
  why, as a hint at the fix: "Email (does not exist)".
  """
  def missing_details_sql(table) do
    [
      "(SELECT rtrim(",
      "CASE WHEN COALESCE(m.phone, '') = '' THEN 'Mobile phone, ' ELSE '' END || ",
      "CASE WHEN COALESCE(m.email, '') = '' THEN 'Email, ' ",
      for(
        {problem, label} <- @email_problems,
        do: "WHEN m.email_problem = '#{problem}' THEN 'Email (#{label}), ' "
      ),
      "ELSE '' END || ",
      "CASE WHEN COALESCE(m.address, '') = '' THEN 'Address' ELSE '' END, ', ') ",
      "FROM members AS m WHERE m.id = ",
      table,
      ".\"id\")"
    ]
  end

  @doc """
  Narrows `query` to current, counted members missing a detail: a report's
  `details_missing`, as in Members missing details.
  """
  def details_missing_query(query, now),
    do: query |> current_query(now) |> counted_query() |> missing_details_query()

  @doc "Narrows `query` to members `missing_details/1` finds something for."
  def missing_details_query(query) do
    where(
      query,
      [m],
      is_nil(m.phone) or m.phone == "" or is_nil(m.email) or m.email == "" or
        not is_nil(m.email_problem) or is_nil(m.address) or m.address == ""
    )
  end

  # The one test of who is on the team, as a query and as current?/2: no leave date by
  # `now`, and not Retired in D4H. Anyone else is retired: SAR Duty's word for a member
  # D4H retired or stopped listing, whichever field says so.

  @doc "Narrows `query` to current members."
  def current_query(query, now), do: where(query, ^current_dynamic(now))

  @doc """
  current_query/2's condition, for a query that ORs it with others or joins members:
  pass the binding name for a joined member.
  """
  def current_dynamic(now, binding \\ nil)

  def current_dynamic(now, nil) do
    dynamic(
      [m],
      (is_nil(m.left_at) or m.left_at > ^now) and
        (is_nil(m.d4h_status) or m.d4h_status != "RETIRED")
    )
  end

  def current_dynamic(now, binding) when is_atom(binding) do
    dynamic(
      [{^binding, m}],
      (is_nil(m.left_at) or m.left_at > ^now) and
        (is_nil(m.d4h_status) or m.d4h_status != "RETIRED")
    )
  end

  @doc """
  Narrows `query` to members on the team at any point in `period`, a filter's period
  (Service.Period): joined before it ends and not left before it starts. `"all"` keeps
  everyone. The Members list's Period, and a report's `on_team(period)`.
  """
  def on_team_query(query, period, _timezone, _now) when period in [nil, "all"], do: query

  def on_team_query(query, period, timezone, now) do
    {start, finish} = Service.Period.bounds(period, timezone, now)

    query
    |> where([m], is_nil(m.joined_at) or m.joined_at < ^finish)
    |> where([m], is_nil(m.left_at) or m.left_at >= ^start)
  end

  @doc "Pure. current_query/2 for one member. A map without those keys is current."
  def current?(member, now) do
    left_at = Map.get(member, :left_at)

    (is_nil(left_at) or DateTime.after?(left_at, now)) and
      Map.get(member, :d4h_status) != "RETIRED"
  end

  @doc """
  Narrows `query` to people, leaving out members a team admin marked not a person. Most
  queries want counted_query/1, which leaves out retiring members too.
  """
  def people_query(query), do: where(query, [m], not m.not_a_person)

  @doc """
  Narrows `query` to the members SAR Duty counts (#514): people_query/1, and not in their
  team's Retiring group. A retiring member is no longer a member, so the Dashboard's
  counts, Missing details, Add members, Take attendance, and organization totals read
  this. Logins don't: not a person changes counts and pickers, never access.
  """
  def counted_query(query), do: where(query, ^counted_dynamic())

  @doc "counted_query/1's condition, on the query's first binding, for Reports' `counted` (#768)."
  def counted_dynamic,
    do:
      dynamic([m], not m.not_a_person and m.id not in subquery(Standing.all_retiring_ids_query()))

  @doc "Pure. counted_query/1 for one current member, given the team's retiring ids."
  def counted?(%Member{} = member, retiring_ids),
    do: not member.not_a_person and not MapSet.member?(retiring_ids, member.id)

  @doc """
  Narrows `query` to the current members of `team` whose attendance clock is older than
  `days` days as of `now` (#366). The clock counts from the latest of: their last
  activity (an attending row on an activity not deleted, any kind), the day they joined,
  the end of an away period that has started, and their latest check-in. Nothing else is
  left out here: standing and groups are filters of their own.
  """
  def not_seen_query(query, %Team{} = team, days, now) do
    {since, since_on, today} = clock_bounds(team, days, now)

    query
    |> current_query(now)
    |> where([m], m.team_id == ^team.id and (is_nil(m.joined_at) or m.joined_at < ^since))
    |> not_in(seen_since(team, since, now))
    |> not_in(back_since(team, since_on, today))
    |> not_in(checked_in_since(team, since_on))
  end

  defp not_in(query, member_ids), do: where(query, [m], m.id not in subquery(member_ids))

  # The last `days` days, whole days on the team's clock (#784), as the time attendance
  # is compared with and the first day away periods and check-ins count from.
  defp clock_bounds(team, days, now) do
    {since, _finish} = Service.DayRange.last(now, team.timezone, days)
    today = Service.Period.today(now, team.timezone)
    {since, Date.add(today, -days), today}
  end

  defp seen_since(team, since, now) do
    now
    |> Attendance.attended()
    |> where([at, activity: a], a.team_id == ^team.id and at.started_at >= ^since)
    |> select([at], at.member_id)
  end

  # An away period that has started and whose day back, the day after it ends, is on or
  # after `since_on`: the same day clock_start/2 counts from.
  defp back_since(team, since_on, today) do
    last_day = Date.add(since_on, -1)

    from p in MemberAwayPeriod,
      where: p.team_id == ^team.id and p.starts_on <= ^today and p.ends_on >= ^last_day,
      select: p.member_id
  end

  defp checked_in_since(team, since_on) do
    from c in MemberCheckIn,
      where: c.team_id == ^team.id and c.checked_in_on >= ^since_on,
      select: c.member_id
  end

  @doc """
  Pure. Where a member's attendance clock starts, as `{why, date}` with `why` one of
  `:attended`, `:checked_in`, `:back`, or `:joined`: the latest of their last activity,
  latest check-in, the day after their latest away period ended, and the day they joined.
  Takes a row with `last_attended_at`, `checked_in_on`, `away_ends_on`, and `member`.
  `nil` when there's none of them: a member with no joined date who has never attended.
  """
  def clock_start(row, timezone) do
    local = &(&1 |> DateTime.shift_zone!(timezone) |> DateTime.to_date())

    [
      {:attended, row.last_attended_at && local.(row.last_attended_at)},
      {:checked_in, row.checked_in_on},
      {:back, row.away_ends_on && Date.add(row.away_ends_on, 1)},
      {:joined, row.member.joined_at && local.(row.member.joined_at)}
    ]
    |> Enum.reject(&is_nil(elem(&1, 1)))
    |> Enum.max_by(&elem(&1, 1), Date, fn -> nil end)
  end

  @doc """
  What clock_start/2 reads besides the last activity, for `member_ids`: by id, each
  member's `away_ends_on`, the last day of their latest away period that has started by
  `today`, and `checked_in_on`, their latest check-in. Members' Attended filter shows it
  (#384).
  """
  def clock_parts(%Team{} = team, member_ids, %Date{} = today) do
    away = team |> last_away_query(member_ids, today) |> Repo.all() |> Map.new()

    checked_in =
      team
      |> MemberCheckIn.latest_query()
      |> where([c], c.member_id in ^member_ids)
      |> Repo.all()
      |> Map.new(&{&1.member_id, &1.checked_in_on})

    Map.new(member_ids, &{&1, %{away_ends_on: away[&1], checked_in_on: checked_in[&1]}})
  end

  defp last_away_query(team, member_ids, today) do
    from p in MemberAwayPeriod,
      where: p.team_id == ^team.id and p.member_id in ^member_ids and p.starts_on <= ^today,
      group_by: p.member_id,
      select: {p.member_id, type(max(p.ends_on), :date)}
  end

  @doc """
  Each of the team's members' last activity (#367), as rows of `member_id` and
  `last_attended_at`: the latest start of a row they attended by `now`, any kind.
  Members who never attended have no row.
  """
  def last_attended_query(%Team{} = team, now) do
    now
    |> Attendance.attended()
    |> where([activity: a], a.team_id == ^team.id)
    |> group_by([at], at.member_id)
    |> select([at], %{member_id: at.member_id, last_attended_at: max(at.started_at)})
  end

  @doc "When the member last attended an activity, or nil: last_attended_query/2 for one."
  def last_attended_at(%Member{} = member, now \\ DateTime.utc_now()) do
    query =
      from row in subquery(last_attended_query(%Team{id: member.team_id}, now)),
        where: row.member_id == ^member.id,
        select: type(row.last_attended_at, :utc_datetime)

    Repo.one(query)
  end

  @doc """
  Whether the member looks like a bot or a shared account: no email, no mobile phone,
  and no attendance. Only a hint; a new member looks the same until their first activity.
  """
  def looks_like_not_a_person?(%Member{not_a_person: true}, _attended?), do: false

  def looks_like_not_a_person?(%Member{} = member, attended?),
    do: blank?(member.phone) and blank?(member.email) and not attended?

  @doc "Whether the member attended any activity by `now`."
  def attended?(%Member{id: id}, now \\ DateTime.utc_now()) do
    now
    |> Attendance.attended()
    |> where([a], a.member_id == ^id)
    |> Repo.exists?()
  end

  @manager_permissions [0, 1]
  @no_access 4

  @doc """
  Whether D4H makes this member one of the team's managers (#57): an OWNER or EDITOR who
  is a current member. Operational status doesn't matter.
  """
  def manager?(%Member{} = member, now),
    do: member.d4h_permission in @manager_permissions and current?(member, now)

  @doc """
  The members this email logs in as (#156): one per team with member logins on, where a
  current member with this email isn't retiring. A member marked not a person, such as a
  sign-in kiosk, logs in like any member. A team where two such
  members share the email is left out, since SAR Duty can't tell whose card to show, and
  so is one where the member has No access, checked after sharing so it never lets the
  other in. One whose access level D4H didn't send logs in.
  With the team, by team name.
  """
  def get_logins(email, now) when is_binary(email) do
    email
    |> logins_query(now)
    |> Repo.all()
    |> Enum.group_by(& &1.team_id)
    |> Enum.flat_map(fn
      {_team_id, [member]} -> [member]
      {_team_id, _shared} -> []
    end)
    |> Enum.reject(&no_access?/1)
    |> Enum.sort_by(& &1.team.name)
  end

  @doc """
  Narrows `query` to members who share an email with another member of their team, both in
  good standing: the ones get_logins/2 leaves out.
  """
  def shares_email_query(query, now) do
    query
    |> good_standing_query(now)
    |> join(:inner, [m], s in subquery(shared_emails_query(now)),
      on: s.team_id == m.team_id and s.email == normalized_email(m.email)
    )
  end

  defp shared_emails_query(now) do
    Member
    |> good_standing_query(now)
    |> where([m], normalized_email(m.email) != "")
    |> group_by([m], [m.team_id, normalized_email(m.email)])
    |> having([m], count(m.id) > 1)
    |> select([m], %{team_id: m.team_id, email: normalized_email(m.email)})
  end

  @doc """
  The member of `team` in good standing who has `email`, other than `member` (nil for a
  new one), or nil. Were `member` to take it, neither could log in (get_logins/2).
  """
  def other_with_email(%Team{} = team, email, member, now) do
    query =
      from m in Member,
        where:
          m.team_id == ^team.id and
            normalized_email(m.email) == ^Service.Email.normalize(email),
        order_by: [m.name, m.id],
        limit: 1

    query = if member, do: where(query, [m], m.id != ^member.id), else: query
    query |> good_standing_query(now) |> Repo.one()
  end

  @doc "The member `email` logs in as with this id, or nil: get_logins/2 for one member."
  def get_login(email, member_id, now),
    do: email |> get_logins(now) |> Enum.find(&(&1.id == member_id))

  defp logins_query(email, now) do
    email = Service.Email.normalize(email)

    Member
    |> join(:inner, [m], t in assoc(m, :team))
    |> where([m, t], t.member_logins and normalized_email(m.email) == ^email)
    |> where([m], m.team_id not in subquery(DemoTeam.team_ids_closed_to_query(email)))
    |> good_standing_query(now)
    |> preload([m, t], team: t)
  end

  @doc """
  Narrows `query` to members in good standing on `now`: current, and not in their team's
  Retiring group (#514). The one rule for whose ID card verifies as active (#893), and
  part of who logs in (get_logins/2). Away, not a person, and No access don't change it.
  """
  def good_standing_query(query, now), do: query |> current_query(now) |> not_retiring_query()

  @doc "good_standing_query/2 for one member, read from `repo`."
  def good_standing?(%Member{id: id} = member, now, repo \\ Repo) do
    current?(member, now) and
      Member |> where([m], m.id == ^id) |> not_retiring_query() |> repo.exists?()
  end

  @doc """
  Narrows `query` to members not in their team's Retiring group (#514), on any team. Read
  through counted_query/1: someone on their way out loses access on their next page once
  a team admin marks them retiring, not weeks later when D4H retires them.
  """
  def not_retiring_query(query),
    do: where(query, [m], m.id not in subquery(Standing.all_retiring_ids_query()))

  @doc """
  Whether this email is a current member on some team, whatever their permission: not
  retired and not left. The bar an admin's email must meet to log in (#141).
  """
  def current_email?(email, now) do
    email = Service.Email.normalize(email)

    Member
    |> where([m], normalized_email(m.email) == ^email)
    |> current_query(now)
    |> Repo.exists?()
  end

  @doc """
  The emails of current members with this phone number, lowercase. D4H keeps numbers as
  typed, so each is normalized here rather than matched in SQL.
  """
  def current_emails_with_phone(e164, now) do
    now
    |> current_phones_and_emails()
    |> Repo.all()
    |> Enum.filter(fn {phone, _email} -> Service.Phone.normalize(phone) == e164 end)
    |> Enum.map(fn {_phone, email} -> Service.Email.normalize(email) end)
    |> Enum.uniq()
  end

  # A demo team's numbers are whatever a visitor typed, so text login never texts one
  # (#857).
  defp current_phones_and_emails(now) do
    Member
    |> where([m], not is_nil(m.phone) and not is_nil(m.email))
    |> where([m], m.team_id not in subquery(DemoTeam.team_ids_query()))
    |> current_query(now)
    |> select([m], {m.phone, m.email})
  end

  def permission_label(0), do: "Owner"
  def permission_label(1), do: "Editor"
  def permission_label(2), do: "Member"
  def permission_label(3), do: "Member+"
  def permission_label(4), do: "No access"
  def permission_label(_), do: "Unknown"

  @doc """
  Narrows `query` to members who can log in to D4H, `true`, or who can't, `false`: a
  known permission other than No access. A member whose permission D4H didn't send is
  in neither.
  """
  def d4h_access_query(query, true),
    do: where(query, [m], not is_nil(m.d4h_permission) and m.d4h_permission != @no_access)

  def d4h_access_query(query, false), do: where(query, [m], m.d4h_permission == @no_access)

  @doc "Pure. Whether D4H says the member has No access, so they can't log in as a member."
  def no_access?(%{d4h_permission: permission}), do: permission == @no_access

  @doc "Pure. d4h_access_query/2's `true` for one member."
  def d4h_access?(%{d4h_permission: permission}),
    do: not is_nil(permission) and permission != @no_access

  @doc """
  Narrows `query` to the members who log in as their team's team admins: the one bar for
  logins (Team.get_managed_by/2), Team admins, and an organization's team admin emails.
  A D4H Owner or Editor, current on `now`, and not retiring. A member marked not a person
  is in: D4H gave it the access, and the Team admins page shows it with its badge.
  """
  def managers_query(query, now) do
    query
    |> where([m], m.d4h_permission in @manager_permissions)
    |> good_standing_query(now)
  end

  @doc """
  Whether the team has a manager (managers_query/2) besides `member`, who can accept what
  `member` sent: their own chores and certificates (#697). False for nil, a SAR Duty admin
  who isn't on the team.
  """
  def other_managers?(_team, nil, _now), do: false

  def other_managers?(%Team{} = team, %Member{} = member, now) do
    Member
    |> where([m], m.team_id == ^team.id and m.id != ^member.id)
    |> managers_query(now)
    |> Repo.exists?()
  end

  @doc """
  The team admins team admin emails go to (#1129): the team's managers (get_managers/2)
  with an email, whose login has opened a team page as one (`users.last_seen_at`) or is
  a SAR Duty admin's, whose visits are never stamped. A to Z by name; two who share an
  email are both here.
  """
  def get_logged_in_managers(%Team{} = team, now) do
    managers = with_email(team, now)

    used =
      managers
      |> Enum.map(&Service.Email.normalize(&1.email))
      |> Enum.uniq()
      |> logged_in_emails()

    Enum.filter(managers, &(Service.Email.normalize(&1.email) in used))
  end

  @doc """
  Who can get notifications (#847): get_logged_in_managers/2, or on a Try a demo team
  every manager with an email, since its people have no logins.
  """
  def get_notified_managers(%Team{} = team, now) do
    if DemoTeam.demo?(team), do: with_email(team, now), else: get_logged_in_managers(team, now)
  end

  defp with_email(team, now) do
    team
    |> get_managers(now)
    |> Enum.reject(&(Service.Email.normalize(&1.email) == ""))
    |> Enum.sort_by(&{String.downcase(&1.name), &1.id})
  end

  defp logged_in_emails([]), do: []

  defp logged_in_emails(emails) do
    App.Accounts.User
    |> where([u], normalized_email(u.email) in ^emails)
    |> where([u], not is_nil(u.last_seen_at) or u.is_admin)
    |> select([u], normalized_email(u.email))
    |> Repo.all()
  end

  @doc """
  Every current member of the team whose email, trimmed and in lowercase, is `email`:
  team admins or not, marked not a person or not. Who a morning email's reader is (#847).
  """
  def get_current_by_email(%Team{} = team, email, now) do
    email = Service.Email.normalize(email)

    Member
    |> where([m], m.team_id == ^team.id and normalized_email(m.email) == ^email)
    |> current_query(now)
    |> order_by([m], asc: m.id)
    |> Repo.all()
  end

  @doc "The team's managers (managers_query/2), by name."
  def get_managers(%Team{} = team, now) do
    Member
    |> where([m], m.team_id == ^team.id)
    |> managers_query(now)
    |> order_by([m], asc: m.name)
    |> Repo.all()
  end

  @doc """
  Who a login is on the team, for "sent by" lines: their member name, or their email when
  no current member has it. Nil for no user.
  """
  def name_for_user(%Team{} = _team, nil, _now), do: nil

  def name_for_user(%Team{} = team, user, now) do
    case find_by_email(team, user.email, now) do
      %Member{name: name} -> name
      nil -> user.email
    end
  end

  @doc """
  The team's current member with this email, or nil when there is none or two share it.
  A team admin replies to invitations as this member (#444), on a team with member
  logins off too.
  """
  def find_by_email(%Team{} = team, email, now) when is_binary(email) do
    email = Service.Email.normalize(email)

    members =
      Member
      |> where([m], m.team_id == ^team.id and normalized_email(m.email) == ^email)
      |> current_query(now)
      |> people_query()
      |> Repo.all()

    case members do
      [member] -> member
      _none_or_shared -> nil
    end
  end

  @doc """
  Saves `problem`, why email to `address` does not arrive, on every member with that
  address, on every team: the mail service blocks the address, not one team's member.
  Only App.Mailer calls it.
  """
  def record_email_problem(address, problem) when is_binary(address) do
    address |> with_email_query() |> Repo.update_all(set: [email_problem: problem])
    :ok
  end

  @doc "Clears what record_email_problem/2 saved, once email to `address` goes out again."
  def clear_email_problem(address) when is_binary(address) do
    address
    |> with_email_query()
    |> where([m], not is_nil(m.email_problem))
    |> Repo.update_all(set: [email_problem: nil])

    :ok
  end

  defp with_email_query(address) do
    address = Service.Email.normalize(address)
    where(Member, [m], normalized_email(m.email) == ^address)
  end

  @doc """
  The team's members in good standing named `name`, ignoring case and extra spaces, read
  from `repo` (#993): a form's task leader is the one member with the name its Task
  Leader's Name holds. Leaves out members who aren't a person.
  """
  def named(%Team{} = team, name, now, repo \\ Repo) when is_binary(name) do
    wanted = same_name(name)

    Member
    |> where([m], m.team_id == ^team.id)
    |> good_standing_query(now)
    |> people_query()
    |> order_by([m], asc: m.id)
    |> repo.all()
    |> Enum.filter(&(same_name(&1.name || "") == wanted))
  end

  @doc "Pure. A name as two spellings of it compare: trimmed, its spaces one, lower case."
  def same_name(name),
    do: name |> String.trim() |> String.replace(~r/\s+/u, " ") |> String.downcase()

  def find!(team, id), do: Repo.get_by!(Member, id: id, team_id: team.id)

  @doc "The team's member with this id, or nil."
  def find(team, id), do: Repo.get_by(Member, id: id, team_id: team.id)

  def get_by(params), do: Repo.get_by(Member, params)

  @doc "get_by/1, and nobody else changes the member until the transaction ends."
  def lock_by(params), do: Member |> lock("FOR NO KEY UPDATE") |> Repo.get_by(params)

  def insert!(params) do
    changeset = Member.build_new_changeset(params)
    Repo.insert!(changeset)
  end

  def update!(%Member{} = record, params) do
    changeset = Member.build_changeset(record, params)
    Repo.update!(changeset)
  end

  @doc """
  The photo's version: `photo_changed_at` as Unix seconds, or 0 when it's empty. The
  photo's URL and its copy's key carry it (#110).
  """
  def photo_version(%Member{photo_changed_at: nil}), do: 0
  def photo_version(%Member{photo_changed_at: changed_at}), do: DateTime.to_unix(changed_at)

  @doc "Where the copy of the member's photo at `version` is kept (#110)."
  def photo_copy_key(%Member{id: id, team_id: team_id}, version) when is_integer(version),
    do: FileStore.key(:teams, team_id, :photo_copy, nil, "#{id}-#{version}.png")

  @doc "The member id and version a photo copy's key names, or nil for any other key."
  def photo_copy_of(key) when is_binary(key) do
    case Regex.run(~r{/(\d+)-(\d+)\.png\z}, key) do
      [_key, id, version] -> {String.to_integer(id), String.to_integer(version)}
      nil -> nil
    end
  end
end
