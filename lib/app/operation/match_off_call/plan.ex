defmodule App.Operation.MatchOffCall.Plan do
  @moduledoc """
  What to change here and what to send, to make one member's off call times and D4H's the
  same (#1267). Pure: `now` is passed in.

  D4H joins times that touch and gives them new ids, so nothing here matches one record
  with another. It compares stretches of time, in three versions: what is here, what D4H
  has now, and what D4H had last time. Each stretch, the times that touch or overlap in any
  of the three, goes one way:

  - Changed only in D4H, it is taken here.
  - Changed only here, it is sent.
  - Changed in both, the later change is kept, whole, so the two never mix.

  What SAR Duty sent since last time explains a difference in D4H, so its own writes are
  never taken for a change made there, even one D4H made and never answered.

  Two kinds of time are a layer over the rest, and no contest reaches them. An away period
  is always off call, whatever D4H says. A day of a repeat made on D4H's website is D4H's:
  it follows D4H, and nothing sent puts anyone on call during one.
  """

  alias App.Model.D4HOffCallList
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias Service.Spans

  @doc """
  - `insert`, `update` (`{time, changes}`), and `delete` make the times here right.
  - `off` and `on` are the stretches to send, as `Service.Spans` spans: off call D4H is
    missing, and off call it has that nothing here covers any more. Empty for a member who
    is not sent.
  """
  defstruct insert: [], update: [], delete: [], off: [], on: []

  # How far ahead a weekly time's days go to D4H.
  @ahead_days 14

  def ahead_days, do: @ahead_days

  @doc """
  `state` has:

  - `times`: the member's rows from `OffCallTime.kept_query/2`, the ones removed here too.
  - `aways`: their away periods.
  - `duties`: D4H's times for them now, or nil when nobody has asked since `last`.
  - `last`: their `D4HOffCallList`, or nil when D4H was never read for them.
  - `sent`: what SAR Duty has sent since `last`, as `{:off | :on, span}`.
  - `send?`: whether D4H gets this member's times.
  - `timezone`: the team's.
  """
  def build(state, %DateTime{} = now) do
    now = DateTime.truncate(now, :second)
    {removed, times} = Enum.split_with(state.times, & &1.removed_at)
    {theirs, ours} = Enum.split_with(times, &(&1.type == :on or OffCallTime.repeat?(&1)))

    base = base(state, now)
    mirrored = mirror(theirs, base)
    base = Map.put(base, :repeats, spans(mirrored, base))
    context = contest(base, state, theirs, ours, removed)

    matched = if state.duties, do: take(ours, context), else: ours
    times |> changes(mirrored ++ matched) |> Map.merge(sends(state, matched, context))
  end

  # The away periods, and D4H's off call hours from now on, now and last time. `own` leaves out the days of
  # repeats, which D4H keeps apart until a time beside one joins it.
  defp base(state, now) do
    last = if state.last, do: state.last.times, else: []
    duties = open(state.duties || last, now)
    last = open(last, now)

    %{
      now: now,
      timezone: state.timezone,
      away: away(state, now),
      duties: duties,
      last_duties: last,
      read_at: state.last && state.last.read_at,
      has: off_spans(duties, now),
      has_own: duties |> Enum.filter(&own?/1) |> off_spans(now),
      has_repeats: duties |> Enum.reject(&own?/1) |> off_spans(now),
      had: off_spans(last, now),
      had_own: last |> Enum.filter(&own?/1) |> off_spans(now),
      had_repeats: last |> Enum.reject(&own?/1) |> off_spans(now)
    }
  end

  defp open(duties, now), do: Enum.filter(duties, &DateTime.after?(&1.ends_at, now))
  defp own?(duty), do: duty.type == :off and is_nil(duty.d4h_repeat_id)

  defp off_spans(duties, now) do
    duties
    |> Enum.filter(&(&1.type == :off))
    |> Enum.map(&Spans.span/1)
    |> Spans.from(DateTime.to_unix(now))
  end

  defp away(state, now) do
    state.aways
    |> Enum.map(&(&1 |> OnCall.away(state.timezone) |> Spans.span()))
    |> Spans.from(DateTime.to_unix(now))
  end

  defp stretches(times, context),
    do: Enum.flat_map(times, &OffCallTime.stretches(&1, context.timezone, context.now))

  defp spans(times, context) when is_list(times) do
    times
    |> Enum.filter(&(&1.type == :off))
    |> stretches(context)
    |> clip(context)
  end

  defp clip(stretches, context),
    do: stretches |> Enum.map(&Spans.span/1) |> Spans.from(DateTime.to_unix(context.now))

  ## Who changed what

  defp contest(base, state, theirs, ours, removed) do
    here = stretches(ours, base)
    removed = stretches(removed, base)

    base
    |> Map.merge(sent(state))
    |> Map.merge(%{
      first?: state.last == nil,
      interrupted?: state.last != nil and state.last.interrupted,
      here: clip(here, base),
      removed: clip(removed, base),
      theirs: spans(theirs, base),
      new_days: here |> new_days(base) |> clip(base),
      edited:
        here |> Enum.filter(&D4HOffCallList.changed_since?(state.last, &1.time)) |> clip(base),
      dates: dates(here, removed)
    })
    |> changed_there()
    |> changed_here()
    |> groups()
  end

  defp sent(state) do
    by_type = Enum.group_by(state.sent, &elem(&1, 0), &elem(&1, 1))
    off = Map.get(by_type, :off, [])
    on = Map.get(by_type, :on, [])
    %{sent: off ++ on, sent_off: off, sent_on: on}
  end

  defp changed_there(context) do
    notes = Enum.filter(context.duties, &note_changed?(&1, context))
    added = Spans.subtract(context.has_own, context.had ++ context.sent_off)
    changed = lost(context) ++ added ++ Enum.map(notes, &Spans.span/1)
    changed = Spans.subtract(changed, context.away)
    Map.merge(context, %{changed_notes: notes, changed_there: changed})
  end

  # A time D4H lost while its on call was off is not one that someone deleted.
  defp lost(%{interrupted?: true}), do: []
  defp lost(context), do: Spans.subtract(context.had_own, context.has ++ context.sent_on)

  defp changed_here(context) do
    covered = context.here ++ context.away ++ context.repeats ++ context.theirs
    let_go = Spans.subtract(context.had_own, covered)
    unsent = Spans.subtract(context.here, context.had ++ context.new_days)

    Map.merge(context, %{
      # With the hours as they were, a new note is still a later change.
      changed_here: let_go ++ unsent ++ context.edited,
      # Hours let go of that no removed time explains were an away period's.
      away_let_go: Spans.subtract(let_go, context.removed)
    })
  end

  # A weekly time's days that have come into the 2 weeks since D4H was last read. D4H
  # was never sent them, so they are no one's change.
  defp new_days(_here, %{read_at: nil}), do: []

  defp new_days(here, %{read_at: read_at}) do
    reached = DateTime.add(read_at, @ahead_days, :day)
    Enum.filter(here, &(&1.on != nil and DateTime.after?(&1.starts_at, reached)))
  end

  # The times that touch or overlap, here, in D4H, or in D4H last time.
  defp groups(context) do
    here = context.here ++ context.removed ++ context.away ++ context.repeats
    Map.put(context, :groups, Spans.union(here ++ context.has ++ context.had))
  end

  # When a person last changed each stretch here.
  defp dates(here, removed) do
    changed = for stretch <- here, at = stretch.time.changed_at, do: {Spans.span(stretch), at}
    changed ++ for(stretch <- removed, do: {Spans.span(stretch), stretch.time.removed_at})
  end

  # D4H's note is not the one it had for those hours. A note SAR Duty's own write dropped,
  # by joining or splitting its time, is not a change.
  defp note_changed?(duty, base) do
    span = [Spans.span(duty)]
    before = Enum.filter(base.last_duties, &(own?(&1) and Spans.overlap?([Spans.span(&1)], span)))

    own?(duty) and before != [] and Enum.all?(before, &(&1.note != duty.note)) and
      (duty.note != nil or not Spans.touch?(base.sent, span))
  end

  ## Which way each stretch goes

  # The groups whose hours are D4H's to say.
  defp taken(context) do
    Enum.filter(context.groups, fn group ->
      cond do
        context.first? -> true
        not Spans.overlap?([group], context.changed_there) -> false
        not Spans.overlap?([group], context.changed_here) -> true
        true -> later_there?(group, context)
      end
    end)
  end

  # A tie goes to D4H, which sends nothing.
  defp later_there?(group, context) do
    there = context |> changed_duties(group) |> Enum.map(&Map.get(&1, :updated_at)) |> latest()
    here = for({span, at} <- context.dates, Spans.overlap?([span], [group]), do: at) |> latest()

    cond do
      # Only a team admin ends an away period, here.
      Spans.overlap?([group], context.away_let_go) -> false
      # A time deleted in D4H has no date there.
      there == nil -> false
      here == nil -> true
      true -> not DateTime.after?(here, there)
    end
  end

  defp changed_duties(context, group) do
    Enum.filter(context.duties, fn duty ->
      own?(duty) and Spans.overlap?([Spans.span(duty)], [group]) and
        not Enum.any?(context.last_duties, &same_time?(&1, duty))
    end)
  end

  defp same_time?(a, b), do: hours(a) == hours(b) and a.note == b.note
  defp hours(time), do: {time.starts_at, time.ends_at}

  defp latest(dates), do: dates |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end)

  ## Taking D4H's changes

  defp take(ours, context) do
    taken = taken(context)

    ours
    |> let_go(gone(taken, ours, context), context)
    |> add(taken, context)
    |> take_notes(taken, context)
  end

  # Hours here that D4H no longer has. Not the ones it never had on their own: a day not
  # sent yet, one under an away period, or one a repeat's day held.
  defp gone(_taken, _ours, %{first?: true}), do: []
  defp gone(_taken, _ours, %{interrupted?: true}), do: []

  defp gone(taken, ours, context) do
    ours
    |> spans(context)
    |> Spans.intersect(taken)
    |> Spans.subtract(context.has ++ context.away ++ context.new_days ++ context.had_repeats)
  end

  defp let_go(ours, [], _context), do: ours
  defp let_go(ours, gone, context), do: Enum.flat_map(ours, &let_go_of(&1, gone, context))

  defp let_go_of(%OffCallTime{days: nil} = time, gone, _context) do
    case Spans.subtract([Spans.span(time)], gone) do
      [] -> []
      [first | rest] -> [put_span(time, first) | Enum.map(rest, &copy(time, &1))]
    end
  end

  defp let_go_of(weekly, gone, context) do
    now = DateTime.to_unix(context.now)

    [weekly]
    |> stretches(context)
    |> Enum.filter(&Spans.overlap?([Spans.span(&1)], gone))
    |> Enum.reduce([weekly], fn stretch, [weekly | once] ->
      left = for {_, to} = span <- Spans.subtract([Spans.span(stretch)], gone), to > now, do: span
      [skip(weekly, stretch) | once ++ Enum.map(left, &copy(weekly, &1))]
    end)
  end

  defp skip(weekly, stretch), do: OffCallTime.skip(weekly, stretch.on)

  defp put_span(time, span) do
    {starts_at, ends_at} = Spans.times(span)
    %{time | starts_at: starts_at, ends_at: ends_at}
  end

  # What is left of a time, as one of its own.
  defp copy(%OffCallTime{} = time, span) do
    %OffCallTime{
      type: :off,
      note: time.note,
      created_by_user_id: time.created_by_user_id,
      changed_at: time.changed_at
    }
    |> put_span(span)
  end

  # Hours D4H has that nothing here covers.
  defp add(ours, taken, context) do
    covered = spans(ours, context) ++ context.away ++ context.repeats

    for duty <- context.duties,
        own?(duty),
        new <- [duty] |> clip(context) |> Spans.intersect(taken) |> Spans.subtract(covered),
        reduce: ours,
        do: (ours -> add_hours(ours, duty, new, context))
  end

  # A time D4H made longer grows here too. A longer day of a weekly time becomes a time of
  # its own, and the day is left out.
  defp add_hours(ours, duty, new, context) do
    grow_once(ours, duty, new) || grow_day(ours, duty, new, context) ||
      [put_span(%OffCallTime{type: :off, note: duty.note}, whole(duty, new, context)) | ours]
  end

  defp grow_once(ours, duty, new) do
    at =
      Enum.find_index(
        ours,
        &(not OffCallTime.weekly?(&1) and part_of?(Spans.span(&1), duty, new))
      )

    if at, do: List.update_at(ours, at, &put_span(&1, around(Spans.span(&1), new)))
  end

  defp grow_day(ours, duty, new, context) do
    day =
      ours
      |> Enum.filter(&OffCallTime.weekly?/1)
      |> stretches(context)
      |> Enum.find(&part_of?(Spans.span(&1), duty, new))

    if day do
      once = copy(day.time, around(Spans.span(day), new))
      [%{once | note: duty.note || once.note} | replace(ours, day.time, skip(day.time, day))]
    end
  end

  # Whether the hours are part of D4H's time, and `new` starts or ends where they do.
  defp part_of?(span, duty, new),
    do: Spans.overlap?([span], [Spans.span(duty)]) and Spans.touch?([span], [new])

  defp around({from, to}, {from_b, to_b}), do: {min(from, from_b), max(to, to_b)}

  # A new time that has started keeps its start.
  defp whole(duty, {from, to}, context) do
    {starts, _ends} = Spans.span(duty)
    if from == DateTime.to_unix(context.now), do: {min(starts, from), to}, else: {from, to}
  end

  defp replace(times, time, new), do: Enum.map(times, &if(&1 == time, do: new, else: &1))

  defp take_notes(ours, taken, context) do
    for duty <- context.changed_notes,
        span = Spans.span(duty),
        Spans.overlap?([span], Spans.subtract(taken, context.away)),
        reduce: ours,
        do: (ours -> Enum.flat_map(ours, &take_note(&1, duty.note, span, context)))
  end

  defp take_note(%OffCallTime{days: nil} = time, note, span, context),
    do: [if(noted?(Spans.span(time), span, context), do: %{time | note: note}, else: time)]

  defp take_note(weekly, note, span, context) do
    [weekly]
    |> stretches(context)
    |> Enum.filter(&noted?(Spans.span(&1), span, context))
    |> Enum.reduce([weekly], fn stretch, [weekly | once] ->
      [skip(weekly, stretch), %{copy(weekly, Spans.span(stretch)) | note: note} | once]
    end)
  end

  defp noted?(time, duty, context),
    do: [time] |> Spans.subtract(context.away) |> Spans.overlap?([duty])

  ## Times only D4H changes

  defp mirror(theirs, context) do
    {on, repeats} = Enum.split_with(theirs, &(&1.type == :on))
    {on_duties, off_duties} = Enum.split_with(context.duties, &(&1.type == :on))
    repeat_duties = Enum.reject(off_duties, &own?/1)

    follow(on, on_duties) ++ follow_repeats(repeats, repeat_duties, context)
  end

  # A row for each of D4H's times, the one with its hours where there is one.
  defp follow(rows, duties) do
    by_hours = Map.new(rows, &{hours(&1), &1})
    Enum.map(duties, &follow_duty(Map.get(by_hours, hours(&1), %OffCallTime{}), &1))
  end

  defp follow_duty(row, duty) do
    fields = Map.take(duty, [:type, :starts_at, :ends_at, :note, :d4h_repeat_id])
    struct!(row, fields)
  end

  # D4H joins a repeat's day with the time beside it, and the day then leaves its repeat
  # there. Its row stays while D4H has those hours, so they never go back on call with the
  # time beside them.
  defp follow_repeats(rows, duties, context) do
    listed = follow(rows, duties)
    hours = MapSet.new(duties, &hours/1)
    left = Enum.reject(rows, &MapSet.member?(hours, hours(&1)))
    changed = Enum.map(duties, &Spans.span/1)
    first_days = first_days(rows, listed)

    joined =
      for row <- left,
          not Spans.overlap?([Spans.span(row)], changed),
          joined <- joined(row, context),
          do: %{joined | d4h_repeat_id: Map.get(first_days, row.d4h_repeat_id, row.d4h_repeat_id)}

    listed ++ joined
  end

  defp joined(row, context) do
    from_now = clip([row], context)

    case Spans.intersect(from_now, context.has_own) do
      ^from_now -> [row]
      [] -> []
      [first | rest] -> [put_span(row, first) | Enum.map(rest, &put_span(%{row | id: nil}, &1))]
    end
  end

  # With a repeat's first day gone, D4H names the next day its parent.
  defp first_days(rows, listed) do
    new = Map.new(listed, &{hours(&1), &1.d4h_repeat_id})

    for row <- rows,
        id = new[hours(row)],
        id != row.d4h_repeat_id,
        into: %{},
        do: {row.d4h_repeat_id, id}
  end

  ## The result

  @fields ~w(starts_at ends_at skipped_on note d4h_repeat_id)a

  defp changes(before, now) do
    by_id = Map.new(before, &{&1.id, &1})
    {kept, new} = Enum.split_with(now, & &1.id)
    changed = for time <- kept, was = by_id[time.id], do: {was, changed(was, time)}
    gone = Map.drop(by_id, Enum.map(kept, & &1.id))

    %__MODULE__{
      insert: new,
      update: Enum.reject(changed, fn {_time, changes} -> changes == %{} end),
      delete: Map.values(gone)
    }
  end

  defp changed(before, now) do
    now
    |> Map.take(@fields)
    |> Map.reject(fn {field, value} -> value == Map.get(before, field) end)
  end

  # Everything here, less what D4H has, is off call it is missing. What D4H has, less
  # everything here, is nobody's any more.
  defp sends(%{send?: false}, _ours, _context), do: %{}

  defp sends(_state, ours, context) do
    here = stretches(ours, context)
    ahead = DateTime.add(context.now, @ahead_days, :day)
    due = Enum.reject(here, &(&1.on != nil and DateTime.after?(&1.starts_at, ahead)))
    covered = clip(here, context) ++ context.away ++ context.repeats ++ context.has_repeats

    %{
      off: Spans.subtract(clip(due, context) ++ context.away, context.has),
      on: Spans.subtract(context.has_own, covered)
    }
  end

  @doc "Whether D4H's times for a member are the ones it had last time, by hours and note."
  def same_list?(duties, last, now), do: listed(duties, now) == listed(last_times(last), now)

  defp last_times(nil), do: []
  defp last_times(%D4HOffCallList{times: times}), do: times

  defp listed(duties, now) do
    duties
    |> open(now)
    |> Enum.map(&{hours(&1), &1.type, &1.note, &1.d4h_repeat_id})
    |> Enum.sort()
  end
end
