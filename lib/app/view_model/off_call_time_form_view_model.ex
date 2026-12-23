defmodule App.ViewModel.OffCallTimeFormViewModel do
  @moduledoc """
  Add off call time, and Change off call time (#1267). Times are on the team's wall clock,
  to the minute, as the browser's boxes send them.

  `until` is one of `offers/1`, as its date and time, or `another`, whose time is `ends_at`.
  Every function that needs the time now, the team's zone, or the time being changed gets
  them in `opts`: `now:`, `timezone:`, and `time:`, nil on Add. `members:` are the ids a
  team admin can pick, and nil when the form has no Member box.
  """
  use App, :view_model

  alias App.Field.TrimmedString
  alias App.Model.OffCallTime
  alias App.Validate
  alias Service.Convert

  @another "another"
  @enter_time "Enter a time."
  @enter_date_time "Enter a date and time."
  @enter_last_day "Enter today or a later day."
  @max_note 60

  @primary_key false
  embedded_schema do
    field :member_id, :integer
    field :often, Ecto.Enum, values: [:once, :weekly], default: :once
    field :starts_at, :naive_datetime
    field :until, :string
    field :ends_at, :naive_datetime
    field :days, {:array, :integer}, default: []
    field :start_time, :time
    field :finish_time, :time
    field :last_on, :date
    field :note, TrimmedString, redact: true
  end

  @fields [
    :member_id,
    :often,
    :starts_at,
    :until,
    :ends_at,
    :days,
    :start_time,
    :finish_time,
    :last_on,
    :note
  ]

  def another, do: @another
  def max_note, do: @max_note

  @doc "The form Add off call opens with: from now to the first offer, or every week for 3 months."
  def add(now, timezone) do
    starts_at = local(now, timezone)

    %__MODULE__{
      starts_at: starts_at,
      until: starts_at |> offers() |> hd() |> input_text(),
      last_on: starts_at |> NaiveDateTime.to_date() |> Date.shift(month: 3)
    }
  end

  @doc "The form for a time to change."
  def change(%OffCallTime{days: nil} = time, timezone) do
    ends_at = local(time.ends_at, timezone)
    starts_at = local(time.starts_at, timezone)
    offered? = ends_at in offers(starts_at)

    %__MODULE__{
      starts_at: starts_at,
      until: if(offered?, do: input_text(ends_at), else: @another),
      ends_at: ends_at,
      note: time.note
    }
  end

  def change(%OffCallTime{} = time, _timezone) do
    fields = Map.take(time, [:days, :start_time, :finish_time, :last_on, :note])
    struct!(%__MODULE__{often: :weekly}, fields)
  end

  @doc "The next three of 06:00 and 18:00 after Start."
  def offers(%NaiveDateTime{} = starts_at) do
    day = NaiveDateTime.to_date(starts_at)

    offers =
      for days <- 0..2, time <- [~T[06:00:00], ~T[18:00:00]] do
        day |> Date.add(days) |> NaiveDateTime.new!(time)
      end

    offers |> Enum.filter(&NaiveDateTime.after?(&1, starts_at)) |> Enum.take(3)
  end

  @doc """
  `params` after a change to Start or Until, with the ones from before it as `was`. A pick
  Start's new three don't offer becomes the first of them, or for a time being changed,
  whose end nobody touched, stays as another time. Another time starts from the end that
  was picked.
  """
  def follow(params, was, opts) do
    starts_at = naive(params["starts_at"])
    offered = if starts_at, do: starts_at |> offers() |> Enum.map(&input_text/1), else: []

    cond do
      params["until"] == @another -> fill_another(params, was["until"])
      starts_at == nil or params["until"] in offered -> params
      opts[:time] && ends_after?(params["until"], starts_at) -> another(params, params["until"])
      true -> Map.put(params, "until", hd(offered))
    end
  end

  defp fill_another(params, was) do
    if blank?(params["ends_at"]) and naive(was), do: another(params, was), else: params
  end

  defp another(params, ends_at),
    do: Map.merge(params, %{"until" => @another, "ends_at" => ends_at})

  defp ends_after?(until, starts_at) do
    ends_at = naive(until)
    ends_at != nil and NaiveDateTime.after?(ends_at, starts_at)
  end

  defp blank?(value), do: value in [nil, ""]

  @doc "The form with `params`, and what it refuses."
  def changeset(%__MODULE__{} = form, params, opts) do
    form
    |> cast(params, @fields, message: &cast_error/2)
    |> validate_member(opts[:members])
    |> validate_hours(opts)
    |> validate_length(:note,
      max: @max_note,
      message: "Keep the note under #{@max_note} characters."
    )
    |> Validate.in_field_order(@fields)
  end

  @doc "The form's values on save, or its errors."
  # :insert, not :validate, so a failed save shows the error summary.
  def validate(form, params, opts), do: form |> changeset(params, opts) |> apply_action(:insert)

  # Something typed that is no date or time reads like a blank box.
  defp cast_error(field, _meta) when field in [:starts_at, :ends_at], do: @enter_date_time
  defp cast_error(field, _meta) when field in [:start_time, :finish_time], do: @enter_time
  defp cast_error(:last_on, _meta), do: @enter_last_day
  defp cast_error(_field, _meta), do: nil

  defp validate_member(changeset, nil), do: changeset

  defp validate_member(changeset, ids) do
    changeset
    |> validate_required(:member_id, message: "Select a member.")
    |> validate_inclusion(:member_id, ids, message: "Select a member.")
  end

  defp validate_hours(changeset, opts) do
    case get_field(changeset, :often) do
      :once -> validate_once(changeset, opts)
      :weekly -> validate_weekly(changeset, opts)
    end
  end

  defp validate_once(changeset, opts) do
    changeset = validate_required(changeset, :starts_at, message: @enter_date_time)
    field = if get_field(changeset, :until) == @another, do: :ends_at, else: :until
    form = apply_changes(changeset)

    cond do
      changeset.errors[field] -> changeset
      ends_at(form) == nil -> add_error(changeset, field, @enter_date_time)
      changeset.errors[:starts_at] -> changeset
      error = hours_error(once_hours(form, opts), opts) -> add_error(changeset, field, error)
      true -> changeset
    end
  end

  defp hours_error({starts_at, ends_at}, opts) do
    cond do
      not DateTime.after?(ends_at, starts_at) -> "Enter a time after the start."
      # A new note for a time that ended since the form opened still saves.
      same_hours?(opts[:time], starts_at, ends_at) -> nil
      not DateTime.after?(ends_at, opts[:now]) -> "Enter a time that is still to come."
      true -> nil
    end
  end

  defp same_hours?(nil, _starts_at, _ends_at), do: false

  defp same_hours?(time, starts_at, ends_at),
    do: {time.starts_at, time.ends_at} == {starts_at, ends_at}

  defp validate_weekly(changeset, opts) do
    changeset =
      changeset
      |> update_change(:days, &(&1 |> Enum.uniq() |> Enum.sort()))
      |> validate_days()
      |> validate_required([:start_time, :finish_time], message: @enter_time)
      |> validate_required(:last_on, message: @enter_last_day)

    if changeset.errors == [], do: validate_last_day(changeset, opts), else: changeset
  end

  defp validate_days(changeset) do
    days = get_field(changeset, :days)

    if days != [] and Enum.all?(days, &(&1 in 1..7)),
      do: changeset,
      else: add_error(changeset, :days, "Select at least one day.")
  end

  # A night that starts on Last day still runs to its finish, so it counts.
  defp validate_last_day(changeset, opts) do
    weekly = weekly_hours(apply_changes(changeset))
    today = Convert.local_date(opts[:now], opts[:timezone])

    cond do
      opts[:time] && weekly == Map.take(opts[:time], Map.keys(weekly)) ->
        changeset

      Date.before?(weekly.last_on, today) ->
        add_error(changeset, :last_on, @enter_last_day)

      OffCallTime |> struct!(weekly) |> OffCallTime.stretches(opts[:timezone], opts[:now]) == [] ->
        add_error(changeset, :last_on, "Enter a last day on or after the first of these days.")

      true ->
        changeset
    end
  end

  @doc "What to save from a checked form: for a time to change, only what the person changed."
  def fields(%__MODULE__{} = form, opts) do
    note = if form.note != "", do: form.note
    hours = hours(form, opts)

    case opts[:time] do
      nil ->
        Map.put(hours, :note, note)

      time ->
        hours = if hours == Map.take(time, Map.keys(hours)), do: %{}, else: hours
        if note == time.note, do: hours, else: Map.put(hours, :note, note)
    end
  end

  defp hours(%__MODULE__{often: :weekly} = form, _opts), do: weekly_hours(form)

  defp hours(%__MODULE__{often: :once} = form, opts) do
    {starts_at, ends_at} = once_hours(form, opts)
    %{starts_at: starts_at, ends_at: ends_at}
  end

  defp weekly_hours(form), do: Map.take(form, [:days, :start_time, :finish_time, :last_on])

  defp once_hours(form, opts) do
    time = opts[:time]

    {utc(form.starts_at, time && time.starts_at, opts[:timezone]),
     utc(ends_at(form), time && time.ends_at, opts[:timezone])}
  end

  defp ends_at(%{until: @another, ends_at: ends_at}), do: ends_at
  defp ends_at(%{until: until}), do: naive(until)

  # An end nobody touched stays as it was, with the seconds the box leaves out.
  defp utc(naive, was, timezone) do
    if was && local(was, timezone) == naive,
      do: was,
      else:
        naive
        |> NaiveDateTime.to_date()
        |> Convert.local_to_utc(NaiveDateTime.to_time(naive), timezone)
  end

  defp local(at, timezone) do
    {date, time} = Convert.utc_to_local(at, timezone)
    NaiveDateTime.new!(date, %{time | second: 0})
  end

  defp naive(value) do
    case Ecto.Type.cast(:naive_datetime, value) do
      {:ok, %NaiveDateTime{} = naive} -> naive
      _blank_or_not_a_time -> nil
    end
  end

  defp input_text(%NaiveDateTime{} = naive), do: Calendar.strftime(naive, "%Y-%m-%dT%H:%M")

  @doc "Until's offers for Start as typed, as `{value, naive}`, or nil while Start has no time."
  def options(starts_at) do
    if starts_at = naive(starts_at), do: starts_at |> offers() |> Enum.map(&{input_text(&1), &1})
  end
end
