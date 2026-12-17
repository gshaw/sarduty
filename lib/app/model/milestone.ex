defmodule App.Model.Milestone do
  @moduledoc """
  Members' milestones (#389), worked out in one SQL query (#1187) from attendance,
  `joined_at`, and away periods each time it runs, so past ones show on day one and
  nothing is stored. The Milestones page, reports' `milestones`, a member's sidebar, Your
  membership, and the Standing tab all read it.

  - **Hours**: 100, 250, 500, 1,000, then every 1,000. Every attended activity counts,
    not only those with an hours tag, by `Attendance.minutes_dynamic/0`, and the row that
    takes the running total to a line dates it and is its activity.
  - **Years on the team**: 1, 5, 10, then every 5, counted from the local day of
    `joined_at` without the days in away periods. Teams reopen a rejoining member's D4H
    record, so SAR Duty adds a gap of more than 30 days as an away period (#1189); leave
    is left out the same way.
  - **Incidents**: the first, 10, 25, 50, 100, then every 100, dated by the incident.

  A typical team's middle member has about 90 hours a year and the top tenth about 400,
  which set the hour lines.
  """

  import Ecto.Query

  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.Member
  alias App.Model.Team
  alias App.Repo
  alias App.Report.LocalTime
  alias App.Report.SQL

  # Lines the query can reach: far past any member, and small enough to pass as one
  # parameter.
  @most %{hours: 100_000, years: 100, incidents: 10_000}

  @doc "The lines for a kind, in order, up to `max`."
  def lines(:hours, max), do: stepped([100, 250, 500, 1000], 1000, max)
  def lines(:years, max), do: stepped([1, 5, 10], 5, max)
  def lines(:incidents, max), do: stepped([1, 10, 25, 50, 100], 100, max)

  @doc "Every line the query can reach, `{kind, count}`."
  def every,
    do: for({kind, max} <- @most, count <- lines(kind, max), do: {kind, count})

  @doc """
  A milestone's text in SQL, from its `kind` and `count` columns: "2,000 hours", "1 year
  on the team", "First incident", as `Web.Components.MilestoneList.title/1` writes it. A
  test keeps the two in agreement.
  """
  def text_sql,
    do: """
    CASE kind
      WHEN 'hours' THEN printf('%,d hours', count)
      WHEN 'years' THEN CASE count WHEN 1 THEN '1 year on the team' ELSE printf('%d years on the team', count) END
      ELSE CASE count WHEN 1 THEN 'First incident' ELSE printf('%,d incidents', count) END
    END
    """

  defp stepped(firsts, step, max) do
    last = List.last(firsts)
    more = Stream.iterate(last + step, &(&1 + step))
    firsts |> Stream.concat(more) |> Enum.take_while(&(&1 <= max))
  end

  @doc """
  The query, as `{sql, params}`: a row for each milestone reached by `now`, with `id`,
  `member_id`, `kind` ('hours', 'years', or 'incidents'), `count`, `milestone` (its text,
  as `Web.Components.MilestoneList.title/1` writes it), `reached` (the row's start, or
  the start of the anniversary's local day, as UTC text), `day` (the local date), and
  `activity_id` (nil for years).

  `id` numbers them by member, then years, hours, and incidents, the bigger count first,
  so sorting by it orders one member's day. Pass `member:` for one member's, whatever
  their standing; without it, the team's current members' (`Member.current_query/2`).
  """
  def query(%Team{} = team, %DateTime{} = now, opts \\ []) do
    repo = Keyword.get(opts, :repo, Repo)
    today = Service.Period.today(now, team.timezone)

    SQL.join([
      {"WITH RECURSIVE mem AS (", []},
      to_sql(repo, members(team, now, opts[:member])),
      {"), lines AS (SELECT value ->> 0 AS kind, value ->> 1 AS n FROM json_each(?)), att AS (",
       [lines_json()]},
      to_sql(repo, attended(team, now, opts[:member])),
      {[") ", body(team.timezone)], [team.id, Date.to_iso8601(today), Date.to_iso8601(today)]}
    ])
  end

  @doc """
  One member's milestones, newest first, each `%{kind: :hours | :years | :incidents,
  count:, on: %Date{}, activity:}`, `activity` with its `title` and nil for years. Expects
  the member with its team.
  """
  def for_member(%Member{team: %Team{} = team} = member, now) do
    {sql, params} = query(team, now, member: member)

    %{rows: rows} =
      Repo.query!(
        ["SELECT kind, count, day, activity_id FROM (", sql, ") ORDER BY day DESC, id"],
        Enum.map(params, &SQL.param/1)
      )

    titles = activity_titles(team, for([_, _, _, id] <- rows, id, do: id))
    Enum.map(rows, &for_member_row(&1, titles))
  end

  defp for_member_row([kind, count, day, activity_id], titles),
    do: %{
      kind: String.to_existing_atom(kind),
      count: count,
      on: Date.from_iso8601!(day),
      activity: activity_id && %{id: activity_id, title: Map.fetch!(titles, activity_id)}
    }

  defp activity_titles(_team, []), do: %{}

  defp activity_titles(team, ids) do
    query =
      from(a in Activity,
        where: a.team_id == ^team.id and a.id in ^ids,
        select: {a.id, a.title}
      )

    query |> Repo.all() |> Map.new()
  end

  defp members(team, _now, %Member{} = member),
    do:
      from(m in Member,
        where: m.team_id == ^team.id and m.id == ^member.id,
        select: %{id: m.id, joined_at: m.joined_at}
      )

  defp members(team, now, nil) do
    query =
      from(m in Member, where: m.team_id == ^team.id, select: %{id: m.id, joined_at: m.joined_at})

    Member.current_query(query, now)
  end

  defp attended(team, now, member) do
    now
    |> Attendance.attended()
    |> where([activity: a], a.team_id == ^team.id)
    |> then(&if(member, do: where(&1, [r], r.member_id == ^member.id), else: &1))
    |> select(
      ^%{
        id: dynamic([r], r.id),
        member_id: dynamic([r], r.member_id),
        activity_id: dynamic([r], r.activity_id),
        started_at: dynamic([r], r.started_at),
        incident: dynamic([activity: a], a.activity_kind == "incident"),
        minutes: Attendance.minutes_dynamic()
      }
    )
  end

  # Through a subquery, so each column keeps its name.
  defp to_sql(repo, query), do: repo.to_sql(:all, from(s in subquery(query), select: s))

  defp lines_json, do: every() |> Enum.map(&Tuple.to_list/1) |> Jason.encode!()

  # `mem` is the members, `lines` every line, and `att` their attended rows. The running
  # totals cross the hours and incidents lines; each anniversary is moved past the away
  # periods before it, merged first, one period at a time, since a move can reach the
  # next. Only the lines some member reaches join the rows: all of them took South
  # Fraser's 16,000 rows from 80 ms to 1 s. Params, in order: the team, then today twice.
  defp body(timezone) do
    local_day = &["date(", LocalTime.args(&1, timezone), ")"]

    [
      """
      , run AS MATERIALIZED (
        SELECT att.*,
          SUM(att.minutes) OVER w AS through,
          SUM(att.minutes) OVER w - att.minutes AS before,
          SUM(att.incident) OVER w AS incidents
        FROM att WHERE att.member_id IN (SELECT id FROM mem)
        WINDOW w AS (PARTITION BY att.member_id ORDER BY att.started_at NULLS FIRST, att.id ROWS UNBOUNDED PRECEDING)
      ), reachable AS MATERIALIZED (
        SELECT kind, n FROM lines
        WHERE n <= CASE kind WHEN 'hours' THEN (SELECT max(through) FROM run) / 60
          WHEN 'incidents' THEN (SELECT max(incidents) FROM run) ELSE n END
      ), crossed AS (
        SELECT r.member_id, 'hours' AS kind, l.n AS count, r.started_at AS reached, r.activity_id
        FROM run AS r JOIN reachable AS l ON l.kind = 'hours' AND l.n * 60 > r.before AND l.n * 60 <= r.through
        UNION ALL
        SELECT r.member_id, 'incidents', l.n, r.started_at, r.activity_id
        FROM run AS r JOIN reachable AS l ON l.kind = 'incidents' AND l.n = r.incidents
        WHERE r.incident
      ), joined AS (
        SELECT id AS member_id, \
      """,
      local_day.("joined_at"),
      """
       AS day FROM mem WHERE joined_at IS NOT NULL
      ), away AS (
        SELECT p.member_id, max(p.starts_on, j.day) AS first, p.ends_on AS last
        FROM member_away_periods AS p JOIN joined AS j ON j.member_id = p.member_id
        WHERE p.team_id = ? AND p.ends_on >= j.day
      ), marked AS (
        SELECT away.*, CASE WHEN first <= date(MAX(last) OVER (PARTITION BY member_id ORDER BY first, last
          ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), '+1 day') THEN 0 ELSE 1 END AS starts
        FROM away
      ), islands AS (
        SELECT marked.*, SUM(starts) OVER (PARTITION BY member_id ORDER BY first, last
          ROWS UNBOUNDED PRECEDING) AS island
        FROM marked
      ), gaps AS (
        SELECT member_id, MIN(first) AS first, MAX(last) AS last,
          ROW_NUMBER() OVER (PARTITION BY member_id ORDER BY MIN(first)) AS k
        FROM islands GROUP BY member_id, island
      ), shifted AS (
        SELECT j.member_id, l.n AS count, j.day, CAST(substr(j.day, 1, 4) AS INTEGER) + l.n AS year
        FROM joined AS j JOIN lines AS l
          ON l.kind = 'years' AND l.n <= CAST(substr(?, 1, 4) AS INTEGER) - CAST(substr(j.day, 1, 4) AS INTEGER)
      ), anniversaries AS (
        SELECT member_id, count,
          CASE WHEN substr(day, 6) = '02-29' AND date(printf('%04d-02-29', year)) != printf('%04d-02-29', year)
            THEN printf('%04d-02-28', year) ELSE printf('%04d', year) || substr(day, 5) END AS day
        FROM shifted
      ), pushed (member_id, count, day, k) AS (
        SELECT member_id, count, day, 0 FROM anniversaries
        UNION ALL
        SELECT p.member_id, p.count,
          CASE WHEN g.first <= p.day
            THEN date(p.day, '+' || CAST(julianday(g.last) - julianday(g.first) + 1 AS INTEGER) || ' days')
            ELSE p.day END,
          p.k + 1
        FROM pushed AS p JOIN gaps AS g ON g.member_id = p.member_id AND g.k = p.k + 1
      ), years AS (
        SELECT p.member_id, p.count, p.day FROM pushed AS p
        WHERE p.day <= ?
          AND NOT EXISTS (SELECT 1 FROM gaps AS g WHERE g.member_id = p.member_id AND g.k = p.k + 1)
      ), every AS (
        SELECT member_id, kind, count, reached, \
      """,
      local_day.("reached"),
      """
       AS day, activity_id FROM crossed
        UNION ALL
        SELECT member_id, 'years', count, \
      """,
      LocalTime.day_start("day", timezone),
      """
      , day, NULL FROM years
      )
      SELECT
        ROW_NUMBER() OVER (ORDER BY member_id,
          CASE kind WHEN 'years' THEN 0 WHEN 'hours' THEN 1 ELSE 2 END, count DESC) AS id,
        member_id, kind, count, \
      """,
      text_sql(),
      """
       AS milestone, reached, day, activity_id
      FROM every
      """
    ]
  end
end
