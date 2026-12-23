defmodule App.ViewModel.OffCallTimeFormViewModelTest do
  use ExUnit.Case, async: true

  alias App.Model.OffCallTime
  alias App.ViewModel.OffCallTimeFormViewModel

  # Saturday Dec 26, 2026, 10:20 in Vancouver, which is UTC-7 all year from Nov 2026.
  @now ~U[2026-12-26 17:20:40Z]
  @zone "America/Vancouver"

  defp opts(more \\ []), do: Keyword.merge([now: @now, timezone: @zone, time: nil], more)
  defp add, do: OffCallTimeFormViewModel.add(@now, @zone)

  defp validate(params, opts \\ opts(), form \\ add()),
    do: OffCallTimeFormViewModel.validate(form, params, opts)

  defp errors(params, opts \\ opts()) do
    {:error, changeset} = validate(params, opts)
    for {field, {message, _}} <- changeset.errors, do: {field, message}
  end

  defp weekly(params) do
    Map.merge(
      %{
        "often" => "weekly",
        "days" => ["", "1", "3"],
        "start_time" => "07:00",
        "finish_time" => "16:00",
        "last_on" => "2027-03-26"
      },
      params
    )
  end

  defp once_time(attrs \\ %{}) do
    struct!(
      %OffCallTime{
        starts_at: ~U[2026-12-26 17:20:40Z],
        ends_at: ~U[2026-12-27 01:00:00Z],
        note: "Skiing"
      },
      attrs
    )
  end

  test "opens from now to the first offer, and every week for 3 months" do
    assert %{often: :once, until: "2026-12-26T18:00", last_on: ~D[2027-03-26], days: []} = add()
    assert add().starts_at == ~N[2026-12-26 10:20:00]
  end

  test "Until offers the next three of 06:00 and 18:00 after Start" do
    for {start, offers} <- [
          {~N[2027-01-02 08:00:00],
           [~N[2027-01-02 18:00:00], ~N[2027-01-03 06:00:00], ~N[2027-01-03 18:00:00]]},
          {~N[2027-01-02 18:00:00],
           [~N[2027-01-03 06:00:00], ~N[2027-01-03 18:00:00], ~N[2027-01-04 06:00:00]]},
          {~N[2027-01-02 06:00:00],
           [~N[2027-01-02 18:00:00], ~N[2027-01-03 06:00:00], ~N[2027-01-03 18:00:00]]},
          {~N[2027-01-02 05:59:00],
           [~N[2027-01-02 06:00:00], ~N[2027-01-02 18:00:00], ~N[2027-01-03 06:00:00]]}
        ],
        do: assert(OffCallTimeFormViewModel.offers(start) == offers)

    assert OffCallTimeFormViewModel.options("") == nil
    assert OffCallTimeFormViewModel.options("soon") == nil

    assert [{"2027-01-02T18:00", ~N[2027-01-02 18:00:00]} | _] =
             OffCallTimeFormViewModel.options("2027-01-02T08:00")
  end

  describe "follow/3, after a change to Start or Until" do
    test "a pick the new three still offer stays, and any other is the first of them" do
      was = %{"starts_at" => "2027-01-02T08:00", "until" => "2027-01-03T06:00"}

      kept =
        OffCallTimeFormViewModel.follow(%{was | "starts_at" => "2027-01-02T20:00"}, was, opts())

      assert kept["until"] == "2027-01-03T06:00"

      moved =
        OffCallTimeFormViewModel.follow(%{was | "starts_at" => "2027-01-09T08:00"}, was, opts())

      assert moved["until"] == "2027-01-09T18:00"
    end

    test "with no Start, the pick stays" do
      was = %{"starts_at" => "2027-01-02T08:00", "until" => "2027-01-03T06:00"}

      assert %{"until" => "2027-01-03T06:00"} =
               OffCallTimeFormViewModel.follow(%{was | "starts_at" => ""}, was, opts())
    end

    test "Another time starts from the end that was picked, and keeps one typed" do
      was = %{"starts_at" => "2027-01-02T08:00", "until" => "2027-01-03T06:00"}

      assert %{"ends_at" => "2027-01-03T06:00"} =
               OffCallTimeFormViewModel.follow(%{was | "until" => "another"}, was, opts())

      typed = Map.put(was, "ends_at", "2027-01-05T12:00")

      assert %{"ends_at" => "2027-01-05T12:00"} =
               OffCallTimeFormViewModel.follow(%{typed | "until" => "another"}, typed, opts())
    end

    test "on Change, an end nobody touched stays as it was" do
      was = %{"starts_at" => "2027-01-02T08:00", "until" => "2027-01-03T06:00"}
      params = %{was | "starts_at" => "2027-01-01T08:00"}

      assert %{"until" => "another", "ends_at" => "2027-01-03T06:00"} =
               OffCallTimeFormViewModel.follow(params, was, opts(time: once_time()))
    end
  end

  describe "a time once" do
    test "saves on the team's clock, with a start that has passed" do
      form = add()
      later = opts(now: DateTime.add(@now, 5, :minute))

      assert {:ok, form} =
               OffCallTimeFormViewModel.validate(
                 form,
                 %{"until" => form.until, "note" => " "},
                 later
               )

      assert OffCallTimeFormViewModel.fields(form, later) == %{
               starts_at: ~U[2026-12-26 17:20:00Z],
               ends_at: ~U[2026-12-27 01:00:00Z],
               note: nil
             }
    end

    test "refuses a blank, an end at or before the start, and one that has passed" do
      another = %{"until" => "another"}

      assert errors(%{"starts_at" => ""}) == [starts_at: "Enter a date and time."]
      assert errors(%{"starts_at" => "soon"}) == [starts_at: "Enter a date and time."]
      assert errors(%{"until" => ""}) == [until: "Enter a date and time."]
      assert errors(another) == [ends_at: "Enter a date and time."]
      assert errors(Map.put(another, "ends_at", "x")) == [ends_at: "Enter a date and time."]

      for ends_at <- ["2026-12-26T10:20", "2026-12-26T09:00"] do
        assert errors(Map.put(another, "ends_at", ends_at)) == [
                 ends_at: "Enter a time after the start."
               ]
      end

      assert errors(%{"starts_at" => "2027-01-09T08:00", "until" => "2027-01-02T18:00"}) ==
               [until: "Enter a time after the start."]

      yesterday = %{"starts_at" => "2026-12-25T08:00", "until" => "2026-12-25T18:00"}
      assert errors(yesterday) == [until: "Enter a time that is still to come."]
    end

    test "changed, saves only what the person changed, seconds and all" do
      time = once_time()
      opts = opts(time: time)
      form = OffCallTimeFormViewModel.change(time, @zone)
      assert %{until: "2026-12-26T18:00", starts_at: ~N[2026-12-26 10:20:00]} = form

      assert {:ok, same} = OffCallTimeFormViewModel.validate(form, %{}, opts)
      assert OffCallTimeFormViewModel.fields(same, opts) == %{}

      assert {:ok, noted} = OffCallTimeFormViewModel.validate(form, %{"note" => ""}, opts)
      assert OffCallTimeFormViewModel.fields(noted, opts) == %{note: nil}

      longer = %{"until" => "another", "ends_at" => "2026-12-26T20:00"}
      assert {:ok, longer} = OffCallTimeFormViewModel.validate(form, longer, opts)

      assert OffCallTimeFormViewModel.fields(longer, opts) == %{
               starts_at: ~U[2026-12-26 17:20:40Z],
               ends_at: ~U[2026-12-27 03:00:00Z]
             }
    end

    test "opens on Another time when its end is no offer, and a note alone saves until it is over" do
      time = once_time(ends_at: ~U[2026-12-26 20:30:00Z])

      assert %{until: "another", ends_at: ~N[2026-12-26 13:30:00]} =
               form = OffCallTimeFormViewModel.change(time, @zone)

      note = %{"note" => "Hockey"}
      sooner = opts(time: time, now: ~U[2026-12-26 20:29:00Z])
      assert {:ok, noted} = OffCallTimeFormViewModel.validate(form, note, sooner)
      assert OffCallTimeFormViewModel.fields(noted, sooner) == %{note: "Hockey"}

      over = opts(time: time, now: time.ends_at)
      assert {:error, changeset} = OffCallTimeFormViewModel.validate(form, note, over)
      assert [ends_at: {"Enter a time that is still to come.", []}] = changeset.errors
    end
  end

  describe "every week" do
    test "saves the days in order, with the hours and the last day" do
      assert {:ok, form} = validate(weekly(%{"days" => ["", "5", "1", "5"], "note" => "Work"}))

      assert OffCallTimeFormViewModel.fields(form, opts()) == %{
               days: [1, 5],
               start_time: ~T[07:00:00],
               finish_time: ~T[16:00:00],
               last_on: ~D[2027-03-26],
               note: "Work"
             }
    end

    test "refuses no days, a blank time, and a last day with no time left before it" do
      no_day = "Select at least one day."
      today = "Enter today or a later day."

      assert errors(weekly(%{"days" => [""]})) == [days: no_day]
      assert errors(weekly(%{"days" => ["", "8"]})) == [days: no_day]

      assert errors(weekly(%{"start_time" => "", "finish_time" => ""})) == [
               start_time: "Enter a time.",
               finish_time: "Enter a time."
             ]

      for last_on <- ["", "soon", "2026-12-25"],
          do: assert(errors(weekly(%{"last_on" => last_on})) == [last_on: today])

      # Monday and Wednesday, and the last day is this Sunday.
      assert errors(weekly(%{"last_on" => "2026-12-27"})) == [
               last_on: "Enter a last day on or after the first of these days."
             ]
    end

    test "a night that starts on the last day counts, today's included" do
      # Today is Saturday, day 6, and it is 10:20.
      today = %{"days" => ["", "6"], "last_on" => "2026-12-26"}

      assert {:ok, _form} =
               validate(
                 weekly(Map.merge(today, %{"start_time" => "22:00", "finish_time" => "06:00"}))
               )

      assert {:ok, _form} = validate(weekly(Map.put(today, "finish_time", "10:30")))

      assert [last_on: "Enter a last day" <> _] =
               errors(weekly(Map.put(today, "finish_time", "10:00")))
    end

    test "changed, saves only what the person changed" do
      time = %OffCallTime{
        days: [1, 3],
        start_time: ~T[07:00:00],
        finish_time: ~T[16:00:00],
        last_on: ~D[2027-03-26],
        note: "Work"
      }

      form = OffCallTimeFormViewModel.change(time, @zone)
      assert {:ok, same} = OffCallTimeFormViewModel.validate(form, %{}, opts(time: time))
      assert OffCallTimeFormViewModel.fields(same, opts(time: time)) == %{}

      assert {:ok, later} =
               OffCallTimeFormViewModel.validate(
                 form,
                 %{"last_on" => "2027-04-30"},
                 opts(time: time)
               )

      assert OffCallTimeFormViewModel.fields(later, opts(time: time)) == %{
               days: [1, 3],
               start_time: ~T[07:00:00],
               finish_time: ~T[16:00:00],
               last_on: ~D[2027-04-30]
             }
    end
  end

  test "a note takes 60 characters" do
    assert {:ok, _form} = validate(%{"note" => String.duplicate("a", 60)})

    assert errors(%{"note" => String.duplicate("a", 61)}) == [
             note: "Keep the note under 60 characters."
           ]
  end

  test "a team admin picks one of the members it lists" do
    assert errors(%{}, opts(members: [1, 2])) == [member_id: "Select a member."]
    assert errors(%{"member_id" => "3"}, opts(members: [1, 2])) == [member_id: "Select a member."]
    assert {:ok, %{member_id: 2}} = validate(%{"member_id" => "2"}, opts(members: [1, 2]))
  end
end
