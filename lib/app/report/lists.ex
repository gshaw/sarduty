defmodule App.Report.Lists do
  @moduledoc """
  The app's lists that a report draws (#784): the rows, the tiles, the search, the
  filters, the sorts, and the pages. The page keeps its own cells and buttons. A list is
  not on the Reports page; Save as report copies its text with the picks as values.

  Each is `%{slug, name, query}`. A filter's name is the URL param the page has always
  used, so Home's links, such as `status=draft&when=recent`, and bookmarks still open
  the same list.
  """

  @lists [
    %{
      slug: "activities",
      name: "Activities",
      query: """
      select title, started_at, duration
      from activities
      order by started_at desc
      search title, ref_id, tracking_number, tags, description
      switch activity 'Kind'
        option incident 'Incidents' where kind = 'incident' and chore = false
        option exercise 'Exercises' where kind = 'exercise' and chore = false
        option event 'Events' where kind = 'event' and chore = false
        option chores 'Chores' where chore = true
      filter when 'When' default soon
        option soon 'Up to 2 weeks ahead' where started_at <= NEXT_N_DAYS:14 sort date desc
        option upcoming 'Upcoming' where finished_at >= TODAY sort date
        option past 'Past' where finished_at < TODAY sort date desc
        option recent 'Last 30 days' where recent = true sort date desc
        each year(started_at) where year(started_at) = :when
      filter status 'Status'
        option draft 'Draft' where published = false
        option published 'Published' where published = true
      sort id 'Activity' ref_id
      sort date 'Date' started_at
      sort hours 'Duration' duration desc
      page 50
      """
    },
    %{
      slug: "members",
      name: "Members",
      query: """
      select name, ref_id, position, last_attended,
        activity_count(:when, 'all'), attended_minutes(:when, 'all'),
        joined_at, left_at
      from members
      where on_team(:when) and in_group(:group)
      order by name
      search name, position, ref_id
      switch standing 'Standing' default current
        option current 'Not retired' where current = true and standing != 'retiring'
        option active 'Active' where standing = 'active'
        option away 'Away' where standing = 'away'
        option retiring 'Retiring' where standing = 'retiring'
        option retired 'Retired' where standing in ('retired', 'retiring')
        option not_a_person 'Not a person' where standing = 'not_a_person'
      filter when 'Period' default THIS_YEAR
      filter group 'Group'
      filter attended 'Attended'
        option 30 'Not in 30 days' where not_seen(30) = true
        option 60 'Not in 60 days' where not_seen(60) = true
        option 90 'Not in 90 days' where not_seen(90) = true
        option 180 'Not in 180 days' where not_seen(180) = true
        option 365 'Not in a year' where not_seen(365) = true
      sort id 'ID' ref_id nulls last
      sort name 'Member' name
      sort role 'Role' position nulls last
      sort attended 'Last attended' last_attended, name
      sort activities 'Activities' activity_count(:when, 'all'), name
      sort duration 'Hours' attended_minutes(:when, 'all')
      sort date 'Joined' joined_at
      sort retired 'Retired' left_at nulls last
      page 50
      """
    },
    %{
      slug: "milestones",
      name: "Milestones",
      query: """
      select reached, member, milestone, activity
      from milestones
      where reached_in(:when)
      order by date(reached) desc, member.name, id
      label reached 'Date'
      switch kind 'Kind'
        option hours 'Hours' where kind = 'hours'
        option years 'Years' where kind = 'years'
        option incidents 'Incidents' where kind = 'incidents'
      filter member 'Member'
        each member where member = :member
      filter when 'Period' default '90d'
      page 50
      """
    }
  ]

  @doc "The list with `slug`, or nil."
  def get(slug), do: Enum.find(@lists, &(&1.slug == slug))

  @doc "The Activities list."
  def activities, do: get("activities")

  @doc """
  The Members list. Period feeds the Activities and Hours columns as well as the rows. A
  member opens it with `team_admin?: false`, so Attended, a team admin's own filter, and
  the Away tile drop out (decision 4 of #784). Hours in a tag, missing details, items
  held, and access are built-in reports, not filters here (#784 feedback).
  """
  def members, do: get("members")

  @doc """
  The Milestones list (#1187): every current member's milestones, newest day first, then
  members by name, then each member's years, hours, and incidents. It opens on the last
  90 days, for thanking people at a meeting or in a newsletter.
  """
  def milestones, do: get("milestones")
end
