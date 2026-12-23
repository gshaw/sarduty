defmodule App.Model.OffCallTime do
  use App, :model

  alias App.Accounts.User
  alias App.Field.ISODate
  alias App.Model.Member
  alias App.Model.OffCallTime
  alias App.Model.Team
  alias App.Repo
  alias Service.Convert

  # A time a member is off call (#1267). SAR Duty keeps them for every team, and a team
  # with on call in D4H gets a copy there (App.Operation.MatchOffCall). One that has ended
  # stays. A row is one of two kinds, and a check on the table holds it to that:
  #
  # - Once, with `starts_at` and `ends_at`. One with a `d4h_repeat_id` is a day of a repeat
  #   made on D4H's website, which only D4H changes. Type `on` is on call time, for a member
  #   D4H starts off call, and comes only from D4H.
  # - Every week, with the rest: `days` are 1 to 7 from Monday, on the team's clock. A
  #   finish at or before the start is the next day. `last_on` is the last day one can
  #   start, and `skipped_on` the days left out, changed or ended by themselves.
  #
  # `changed_at` is the last change a person made here, and nil for a time from D4H.
  # `removed_at` marks a row that stands for hours ended, changed, or deleted here, kept
  # until D4H has let go of them, so App.Operation.MatchOffCall can tell which change is
  # later. No page reads one. Who is on call is App.Model.OnCall's to say.
  schema "off_call_times" do
    belongs_to :team, Team
    belongs_to :member, Member
    belongs_to :created_by_user, User
    field :type, Ecto.Enum, values: [:off, :on]
    field :starts_at, :utc_datetime
    field :ends_at, :utc_datetime
    field :days, {:array, :integer}
    field :start_time, :time
    field :finish_time, :time
    field :last_on, :date
    field :skipped_on, {:array, ISODate}, default: []
    field :note, :string, redact: true
    field :d4h_repeat_id, :integer
    field :changed_at, :utc_datetime_usec
    field :removed_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  # A mistyped year, such as 3027, must not make a page work out every day until then.
  # D4H's own repeats go 3 years ahead.
  @years_ahead 5

  @hours [:starts_at, :ends_at, :days, :start_time, :finish_time, :last_on, :skipped_on]

  @doc "The fields that say when: the ones D4H's copy depends on."
  def hours(%OffCallTime{} = time), do: Map.take(time, @hours)

  def weekly?(%OffCallTime{days: days}), do: days != nil

  @doc "Whether the time is a day of a repeat made on D4H's website, which is changed there."
  def repeat?(%OffCallTime{d4h_repeat_id: id}), do: id != nil

  @doc """
  Each stretch of the time that ends after `now`, soonest first, as
  `%{starts_at:, ends_at:, on:, time:}`: itself, or one for each day of a weekly time that
  is not left out, where `on` is the day it starts, for the next 5 years.
  """
  def stretches(%OffCallTime{days: nil} = time, _timezone, now) do
    if DateTime.after?(time.ends_at, now),
      do: [%{starts_at: time.starts_at, ends_at: time.ends_at, on: nil, time: time}],
      else: []
  end

  def stretches(%OffCallTime{} = time, timezone, now) do
    # From the day before, whose night can still run.
    first = now |> Convert.local_date(timezone) |> Date.add(-1)
    last = Enum.min([time.last_on, Date.shift(first, year: @years_ahead)], Date)

    for date <- Date.range(first, last, 1),
        Date.day_of_week(date) in time.days,
        date not in time.skipped_on,
        stretch = stretch_on(time, date, timezone),
        DateTime.after?(stretch.ends_at, now),
        # A clock change can leave one with no length.
        DateTime.after?(stretch.ends_at, stretch.starts_at),
        do: stretch
  end

  defp stretch_on(time, date, timezone) do
    %{
      starts_at: Convert.local_to_utc(date, time.start_time, timezone),
      ends_at: time |> finish_day(date) |> Convert.local_to_utc(time.finish_time, timezone),
      on: date,
      time: time
    }
  end

  defp finish_day(time, date),
    do: if(overnight?(time.start_time, time.finish_time), do: Date.add(date, 1), else: date)

  @doc "Whether a weekly time from `start` to `finish` ends the next day."
  def overnight?(%Time{} = start, %Time{} = finish), do: Time.compare(finish, start) != :gt

  @doc "One stretch of a weekly time, as a time entered once."
  def day(%{time: time} = stretch) do
    %OffCallTime{
      team_id: time.team_id,
      member_id: time.member_id,
      created_by_user_id: time.created_by_user_id,
      type: :off,
      note: time.note,
      starts_at: stretch.starts_at,
      ends_at: stretch.ends_at
    }
  end

  @doc "The weekly time without the one that starts on `date`."
  def skip(%OffCallTime{} = weekly, %Date{} = date),
    do: %{weekly | skipped_on: Enum.sort([date | weekly.skipped_on], Date)}

  @doc "Whether the stretch covers `at`."
  def covers?(stretch, at),
    do: not DateTime.after?(stretch.starts_at, at) and DateTime.after?(stretch.ends_at, at)

  @doc """
  The team's times that can still matter: not removed here, and not over. A weekly time
  whose last night may still run is among them, and `stretches/3` says whether it does.
  """
  def open_query(%Team{} = team, now),
    do: team |> kept_query(now) |> where([t], is_nil(t.removed_at))

  @doc "The same, with the ones removed here that D4H may still have."
  def kept_query(%Team{} = team, now) do
    yesterday = now |> Convert.local_date(team.timezone) |> Date.add(-1)

    where(
      OffCallTime,
      [t],
      t.team_id == ^team.id and (t.ends_at > ^now or t.last_on >= ^yesterday)
    )
  end

  def open_by_member(%Team{} = team, now),
    do: team |> open_query(now) |> in_order() |> Repo.all() |> Enum.group_by(& &1.member_id)

  def open_for_member(%Team{} = team, %Member{} = member, now),
    do: team |> open_query(now) |> where(member_id: ^member.id) |> in_order() |> Repo.all()

  # Weekly times last: they have no start.
  defp in_order(query), do: order_by(query, [t], asc_nulls_last: t.starts_at, asc: t.id)

  @doc "The time, unless it was removed here, or nil. A repeat's day is D4H's to change."
  def find(%Team{} = team, id) do
    OffCallTime
    |> where([t], t.team_id == ^team.id and t.id == ^id)
    |> where([t], is_nil(t.removed_at) and is_nil(t.d4h_repeat_id) and t.type == :off)
    |> Repo.one()
  end
end
