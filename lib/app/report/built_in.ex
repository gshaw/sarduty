defmodule App.Report.BuiltIn do
  @moduledoc """
  The reports that come with SAR Duty (#768). They live in code and change with the app:
  a team admin runs one, and copies it to change it.

  Each is `%{slug, name, about, query}`, and `needs:` for one only a team with ID cards,
  Member photos, either (`:photos`), or Checklists runs (runs?/2). A test runs every one,
  so a field that goes fails the build rather than a team admin's report.
  """

  alias App.Adapter.D4H
  alias App.Model.Team

  @reports [
    %{
      slug: "hours-by-member",
      name: "Hours by member",
      about:
        "Each member's attended hours in a year, by kind of activity. Tax credit letters count hours their own way.",
      query: """
      select member, sum(hours)
      from attendance
      where status = 'Attended' and year(activity.started_at) = :year
        and member.counted = true
      group by member
      pivot activity.kind
      order by member.name
      totals
      search member.name
      filter year 'Year' required
        each year(activity.started_at)
      """
    },
    %{
      slug: "activities-with-two-hours-tags",
      name: "Activities with two hours tags",
      about: "Tax credit letters count one of the tags and say nothing about the other.",
      query: """
      select title, started_at, tags
      from activities
      where hours_tag_count > 1 and year(started_at) = :year
      order by started_at desc
      search title, tags
      filter year 'Year' required
        each year(started_at)
      sort title 'Activity' title
      sort started 'Started' started_at
      """
    },
    %{
      slug: "activities-with-no-hours-tag",
      name: "Activities with no hours tag",
      about: "Published activities that tax credit letters count no hours for.",
      query: """
      select title, started_at
      from activities
      where hours_tag_count = 0 and published = true and year(started_at) = :year
      order by started_at desc
      search title
      filter year 'Year' required
        each year(started_at)
      sort title 'Activity' title
      sort started 'Started' started_at
      """
    },
    %{
      slug: "activities-missing-required-fields",
      name: "Activities missing required fields",
      about: "Draft incidents with a required field left empty, newest first.",
      query: """
      select title, started_at
      from activities
      where missing_required_fields = true and started_at <= NOW
      order by started_at desc
      search title
      sort title 'Activity' title
      sort started 'Started' started_at
      """
    },
    %{
      slug: "activities-by-month",
      name: "Activities by month",
      about: "Incidents, exercises, and events in each month: the last 12 months, or a year.",
      query: """
      select year(started_at), month(started_at), count(id)
      from activities
      where started_at <= NOW
      group by year(started_at), month(started_at)
      pivot kind
      order by year(started_at), month(started_at)
      totals
      filter when 'When' required
        option last12 'The last 12 months' where months_since(started_at) < 12
        each year(started_at) where year(started_at) = :when
      chart columns
      """
    },
    # The Dashboard's charts as reports (#826), each ending in its chart line.
    %{
      slug: "activities-this-year",
      name: "Activities this year",
      about: "Activities so far this year, by month, against the same days last year.",
      query: """
      select month(started_at), count(id)
      from activities
      where started_at = THIS_YEAR and started_at <= NOW
      group by month(started_at)
      order by month(started_at)
      label count(id) 'Activities'
      chart stat compare year
      """
    },
    %{
      slug: "incidents-this-year",
      name: "Incidents this year",
      about: "Incidents so far this year, by month, against the same days last year.",
      query: """
      select month(started_at), count(id)
      from activities
      where kind = 'Incident' and started_at = THIS_YEAR and started_at <= NOW
      group by month(started_at)
      order by month(started_at)
      label count(id) 'Incidents'
      chart stat compare year
      """
    },
    %{
      slug: "member-hours-this-year",
      name: "Member hours this year",
      about:
        "Hours members attended so far this year, by month, against the same days last year. Tax credit letters count hours their own way.",
      query: """
      select month(activity.started_at), sum(hours)
      from attendance
      where status = 'Attended' and activity.started_at = THIS_YEAR
        and activity.started_at <= NOW
      group by month(activity.started_at)
      order by month(activity.started_at)
      label sum(hours) 'Member hours'
      chart stat compare year
      """
    },
    %{
      slug: "current-members",
      name: "Current members",
      about: "Members on the team now, people only, not retiring, and how many joined this year.",
      query: """
      select count(id), sum(joined_at = THIS_YEAR)
      from members
      where current = true and counted = true
      label count(id) 'Current members', sum(joined_at = THIS_YEAR) 'Joined this year'
      chart stat
      """
    },
    %{
      slug: "where-the-team-went",
      name: "Where the team went",
      about: "Activities with a place in the last 12 months, near the team's base.",
      query: """
      select title, started_at, kind, place
      from activities
      where place is not null and months_since(started_at) < 12 and started_at <= NOW
      order by started_at desc
      search title
      chart map
      """
    },
    %{
      slug: "every-day-out",
      name: "Every day out",
      about: "How many activities started on each day of the last year.",
      query: """
      select date(started_at), count(id)
      from activities
      where started_at = LAST_N_DAYS:364 and started_at <= NOW
      group by date(started_at)
      order by date(started_at) desc
      label count(id) 'Activities'
      chart calendar
      """
    },
    %{
      slug: "when-incidents-start",
      name: "When incidents start",
      about: "Incidents in the last 3 years, by day of the week and hour.",
      query: """
      select day_of_week(started_at), hour(started_at), count(id)
      from activities
      where kind = 'Incident' and started_at = LAST_N_DAYS:1095
      group by day_of_week(started_at), hour(started_at)
      order by count(id) desc
      label count(id) 'Incidents'
      chart week
      """
    },
    %{
      slug: "busiest-incidents",
      name: "Busiest incidents",
      about: "The 10 incidents with the most hours since the day you pick.",
      query: """
      select title, started_at, attended_count, attended_hours
      from activities
      where kind = 'Incident' and started_at >= :since
      order by attended_hours desc
      limit 10
      """
    },
    %{
      slug: "replies-by-member",
      name: "Replies by member",
      about: "How each active member answered in the last 365 days.",
      query: """
      select member, count(id)
      from attendance
      where activity.started_at = LAST_N_DAYS:365 and member.standing = 'Active'
      group by member
      pivot status
      order by member.name
      search member.name
      """
    },
    %{
      slug: "most-incidents-attended",
      name: "Most incidents attended",
      about: "The 15 members who attended the most incidents last year.",
      query: """
      select member, count(id), sum(hours)
      from attendance
      where status = 'Attended' and activity.kind = 'Incident'
        and activity.started_at = LAST_YEAR
      group by member
      order by count(id) desc
      limit 15
      label count(id) 'Incidents'
      """
    },
    %{
      slug: "not-attended-in-a-year",
      name: "Not attended in a year",
      about:
        "Members to check in with, counted from the attendance clock as Needs attention counts.",
      query: """
      select name, standing, last_attended
      from members
      where counted = true and not_seen(365)
      order by last_attended
      search name
      sort name 'Member' name
      sort attended 'Last attended' last_attended
      """
    },
    %{
      slug: "members-without-a-qualification",
      name: "Members without a qualification",
      about: "Active members who do not hold the qualification you pick.",
      query: """
      select name, position, groups
      from members
      where standing = 'Active' and counted = true
        and qualifications excludes (:qualification)
      order by name
      search name, position
      filter qualification 'Qualification' required
        each qualifications
      sort name 'Member' name
      """
    },
    %{
      slug: "new-members",
      name: "New members this year",
      about: "Members who joined this year.",
      query: """
      select name, joined_at, position
      from members
      where joined_at = THIS_YEAR
      order by joined_at
      search name, position
      sort name 'Member' name
      sort joined 'Joined' joined_at
      """
    },
    %{
      slug: "hours-in-a-tag",
      name: "Hours in a tag",
      about:
        "Each member's activities and hours with a tag you pick, such as rope or swiftwater.",
      query: """
      select name, activity_count(:when, :tag), attended_minutes(:when, :tag)
      from members
      where on_team(:when) and counted = true
      order by attended_minutes(:when, :tag) desc, name
      label activity_count(:when, :tag) 'Activities', attended_minutes(:when, :tag) 'Hours'
      search name
      switch standing 'Standing' default current
        option current 'Not retired' where current = true
        option retired 'Retired' where standing = 'retired'
      filter tag 'Tag'
      filter when 'Period' default THIS_YEAR
      sort name 'Member' name
      sort activities 'Activities' activity_count(:when, :tag), name
      sort hours 'Hours' attended_minutes(:when, :tag), name
      """
    },
    %{
      slug: "members-missing-details",
      name: "Members missing details",
      about:
        "Members with no mobile number, working email, or address, and which they're missing.",
      query: """
      select name, position, missing_details
      from members
      where details_missing = true
      order by name
      search name, position
      sort name 'Member' name
      """
    },
    %{
      slug: "members-who-share-an-email",
      name: "Members who share an email",
      about: "Members with the same email as another member. They cannot log in as members.",
      query: """
      select name, email, position
      from members
      where shares_email = true
      order by email, name
      search name, email
      sort name 'Member' name
      """
    },
    %{
      slug: "members-holding-items",
      name: "Members holding items",
      about: "Who holds the team's items, and, for retiring members, who holds none.",
      query: """
      select name, position, standing
      from members
      where person = true
      order by name
      search name, position
      switch standing 'Standing' default current
        option current 'Not retired' where current = true
        option retiring 'Retiring' where standing = 'retiring'
        option retired 'Retired' where standing = 'retired'
      filter items 'Items' default held
        option held 'Holds some' where holds_items = true
        option none 'Holds none' where holds_items = false
      sort name 'Member' name
      """
    },
    %{
      slug: "members-who-can-log-in",
      name: "Members who can log in",
      about: "Who can log in to the team's records, and who has no access.",
      query: """
      select name, position, standing
      from members
      where person = true
      order by name
      search name, position
      switch standing 'Standing' default current
        option current 'Not retired' where current = true
        option retiring 'Retiring' where standing = 'retiring'
        option retired 'Retired' where standing = 'retired'
      filter access 'Access' default some
        option some 'Can log in' where can_log_in = true
        option none 'No access' where no_access = true
      sort name 'Member' name
      """
    },
    # The Features tab links here, under Every member gets a card (#1012).
    %{
      slug: "members-without-a-photo",
      name: "Members without a photo",
      about: "Current members with no photo, who get no ID card until they have one.",
      needs: :id_cards,
      query: """
      select name, position, id_card
      from members
      where current = true and counted = true and has_photo = false
      order by name
      search name, position
      sort name 'Member' name
      """
    },
    # Every photo on one page (#1177), to spot the gaps before printing cards.
    %{
      slug: "member-photos",
      name: "Member photos",
      about:
        "Every current member's ID card photo, A to Z, with an empty face for those with none.",
      needs: :photos,
      query: """
      select photo, name, position
      from members
      where current = true and counted = true
      order by name
      search name, position
      show as photos
      """
    },
    %{
      slug: "members-with-a-photo-waiting",
      name: "Members with a photo waiting",
      about: "Members who added a photo that waits for a team admin to check it.",
      needs: :member_photos,
      query: """
      select name, position
      from members
      where current = true and counted = true and photo_waiting = true
      order by name
      format name as card
      search name, position
      sort name 'Member' name
      """
    },
    %{
      slug: "members-by-standing",
      name: "Members by standing",
      about: "How many members are active, away, retiring, and retired.",
      query: """
      select standing, count(id)
      from members
      group by standing
      order by count(id) desc
      label count(id) 'Members'
      """
    },
    %{
      slug: "how-long-people-stayed",
      name: "How long people stayed",
      about: "Retired members, by how many whole years they were on the team.",
      query: """
      select years_on_team, count(id)
      from members
      where person = true and standing = 'retired'
      group by years_on_team
      order by years_on_team
      label count(id) 'Members'
      chart columns fill
      """
    },
    %{
      slug: "awards-expiring",
      name: "Awards expiring in 60 days",
      about: "Renewals to record soon.",
      query: """
      select member, qualification, ends_at
      from awards
      where ends_at = NEXT_N_DAYS:60 and member.counted = true
        and member.standing != 'Retired'
      order by ends_at
      search member.name, qualification.title
      sort member 'Member' member.name
      sort expires 'Expires' ends_at
      """
    },
    %{
      slug: "qualification-coverage",
      name: "Qualification coverage",
      about: "How many active members hold each qualification.",
      query: """
      select qualification, count(distinct member)
      from awards
      where current = true and member.standing = 'Active'
      group by qualification
      order by count(distinct member) desc
      label count(distinct member) 'Active members'
      chart bars
      """
    },
    %{
      slug: "equipment-out-of-service",
      name: "Equipment out of service",
      about: "Lost and unserviceable items, and where they were last.",
      query: """
      select title, kind, location
      from equipment
      where status in ('Unserviceable', 'Lost')
      order by location, title
      search title, kind, location
      switch status 'Status'
        option unserviceable 'Unserviceable' where status = 'Unserviceable'
        option lost 'Lost' where status = 'Lost'
      sort title 'Item' title
      sort location 'Location' location
      """
    },
    %{
      slug: "equipment-held-by-retiring-members",
      name: "Equipment held by retired or retiring members",
      about: "Items to get back.",
      query: """
      select title, kind, holder, holder.standing
      from equipment
      where holder.standing in ('Retired', 'Retiring')
      order by holder.name
      """
    },
    %{
      slug: "equipment-expiring",
      name: "Equipment expiring in 90 days",
      about: "Items to replace or check soon.",
      query: """
      select title, kind, location, expires_at
      from equipment
      where expires_at = NEXT_N_DAYS:90
      order by expires_at
      """
    },
    %{
      slug: "equipment-by-kind",
      name: "Equipment by kind and status",
      about: "How many of each kind of equipment are in service, unserviceable, or lost.",
      query: """
      select kind, count(id)
      from equipment
      where type = 'Equipment'
      group by kind
      pivot status
      order by count(id) desc
      limit 20
      """
    },
    %{
      slug: "vehicle-use",
      name: "Vehicle use",
      about: "The activities and distance for each vehicle in a year.",
      query: """
      select item, count(activity), sum(km)
      from equipment_use
      where item.type = 'Vehicle' and year(activity.started_at) = :year
      group by item
      order by sum(km) desc
      label count(activity) 'Activities'
      filter year 'Year' required
        each year(activity.started_at)
      """
    },
    # Checks' Checks done button opens it (#1241).
    %{
      slug: "checks-done",
      name: "Checks done",
      about: "Each check: the item, checklist, who did it, and what it found.",
      needs: :checklists,
      query: """
      select checked_at, item, checklist, member, problem_count, skipped_count, readings
      from checks
      where checked_at = :when
      order by checked_at desc
      filter when 'Period' default '90d'
      filter checklist 'Checklist'
        each checklist where checklist = :checklist
      filter found 'Found'
        option problems 'Problems' where problem_count > 0
        option none 'None' where problem_count = 0
      sort date 'Date' checked_at desc
      sort problems 'Problems' problem_count desc
      sort skipped 'Skipped' skipped_count desc
      page 50
      """
    },
    # A check's lines are saved together, in order, so their ids keep them so.
    %{
      slug: "check-log",
      name: "Check log",
      about: "Every line of every check, with its answer and note.",
      needs: :checklists,
      query: """
      select checked_at, item, checklist, line, answer, note, member
      from check_lines
      where checked_at = :when
      order by checked_at desc, id
      filter when 'Period' default THIS_YEAR
      filter item 'Item'
        each item where item = :item
      filter answer 'Answer'
        each answer where answer = :answer
      page 50
      """
    },
    %{
      slug: "check-problems",
      name: "Check problems",
      about: "Each problem a check found, when it opened, and how it closed.",
      needs: :checklists,
      query: """
      select item, line, note, opened_at, closed_at, closed_as, days_open
      from problems
      order by opened_at desc
      page 50
      """
    },
    %{
      slug: "group-sizes",
      name: "Group sizes",
      about: "How many current members are in each group, largest first.",
      query: """
      select title, member_count
      from groups
      order by member_count desc
      search title
      sort title 'Group' title
      sort members 'Members' member_count desc
      """
    }
  ]

  @doc "Every built-in report, in the order Reports lists them."
  def all, do: @reports

  @doc """
  The built-in reports New report offers to start from, before the first ask: two
  charts and three lists. Those the team can run.
  """
  def starters(%Team{} = team) do
    slugs =
      ~w(activities-by-month hours-by-member qualification-coverage not-attended-in-a-year awards-expiring)

    for slug <- slugs, report = get(slug), runs?(report, team), do: report
  end

  @doc "The built-in reports the team can run, in the order Reports lists them."
  def for_team(%Team{} = team), do: Enum.filter(@reports, &runs?(&1, team))

  @doc "The built-in report with `slug`, or nil."
  def get(slug), do: Enum.find(@reports, &(&1.slug == slug))

  @doc """
  Whether the team can run the report. One with `needs:` reads ID card or member photo
  fields, or checks, which only a team with that feature on has.
  """
  def runs?(%{needs: :id_cards}, %Team{} = team), do: team.id_cards_enabled
  def runs?(%{needs: :member_photos}, %Team{} = team), do: Team.member_photos?(team)

  def runs?(%{needs: :photos}, %Team{} = team),
    do: team.id_cards_enabled or Team.member_photos?(team)

  def runs?(%{needs: :checklists}, %Team{} = team), do: Team.checklists?(team)
  def runs?(_report, %Team{}), do: true

  @doc """
  How to fix a row, for a report a team admin opens to fix what it lists: where its
  hours tags change, in SAR Duty or in `service`'s own app (D4H.service/1).
  """
  def fix("activities-with-two-hours-tags", :records),
    do: "Take each extra tag off with Change tags."

  def fix("activities-with-two-hours-tags", service),
    do:
      "Take each extra tag off with Change tags, or in #{D4H.service_name(service)} for a published one."

  def fix("activities-with-no-hours-tag", :records),
    do: "Set each one's hours with Change tags."

  def fix("activities-with-no-hours-tag", service),
    do: "Set each one's hours tag in #{D4H.service_name(service)}."

  def fix(_slug, _service), do: nil
end
