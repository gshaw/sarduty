defmodule App.Operation.SaveActivity do
  @moduledoc """
  A team admin adds an activity, or changes its details (docs/records.md, #585). plan/4
  turns the form into a change set row; call/5 applies it through App.Operation.ApplyEdit
  and returns the activity as the sync copied it.

  The hours choice sets the activity's tags: the team's primary or secondary hours tag
  (`Activity.hours_tags/1`), or neither, keeping any other tags it has. The place goes as
  the address text and, when it has a pin, the location (#610). On every team, as
  D4H does: a published activity is locked, so only its published flag changes, and only
  an activity that has finished is published, with a tracking number of "" when it has
  none, since D4H refuses a null one. The description goes as HTML
  (Service.DescriptionHTML), and only when it changed; one the editor can't hold is left
  out. On a D4H team, a new activity has `full_team` and `shared` false, as a chore event
  does (#341), so D4H adds no one's attendance. Records ignores them.

  Enough at and Full at (#447) are SAR Duty's own. They ride on the row, as does the hours
  choice when it changes, so History names them (App.ViewData.ChangeHistory), and the
  adapter sends neither: a row with only them makes no request. Once the row applies,
  call/5 writes them to the activity, since a refresh never copies them.
  """

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.ChangeSetRow
  alias App.Model.Team
  alias App.Operation.ApplyEdit
  alias App.Repo
  alias App.ViewModel.ActivityFormViewModel

  @numbers ["enough_at", "full_at"]

  @doc """
  `{:ok, activity}`, `{:error, changeset}` for the form, or `{:error, text}` when the
  store refused the change.
  """
  def call(%Team{} = team, activity, params, %User{} = user, now) do
    form = ActivityFormViewModel.from_activity(activity, team)

    with {:ok, values} <- ActivityFormViewModel.validate(form, params, finished_by(team, now)) do
      tag_ids =
        team
        |> D4H.build_context_from_team()
        |> D4H.fetch_tags()
        |> Map.new(&{&1.title, &1.d4h_tag_id})

      case plan(activity, values, tag_ids, team) do
        :unchanged -> {:ok, activity}
        row -> apply_row(team, user, activity, row, now)
      end
    end
  end

  # D4H, and Records with it, refuses to publish an activity that has not happened (409),
  # so the form says so.
  defp finished_by(team, now) do
    {date, time} = Service.Convert.utc_to_local(now, team.timezone)
    [finished_by: NaiveDateTime.new!(date, time)]
  end

  defp apply_row(team, user, activity, row, now) do
    with {:ok, d4h_activity_id} <-
           ApplyEdit.call(team, user, row, now, activity_id: activity && activity.id),
         {:ok, saved} <-
           Activity
           |> Repo.get_by(team_id: team.id, d4h_activity_id: d4h_activity_id)
           |> put_enough_and_full(row) do
      if saved, do: Activity.changed(saved)
      {:ok, saved}
    end
  end

  # The copy hasn't caught up with a new activity: the caller says so.
  defp put_enough_and_full(nil, _row), do: {:ok, nil}

  defp put_enough_and_full(activity, %ChangeSetRow{new_value: new}) do
    if Enum.any?(@numbers, &Map.has_key?(new, &1)),
      do:
        {:ok,
         Activity.put_enough_and_full(activity, %{
           enough_at: Map.get(new, "enough_at", activity.enough_at),
           full_at: Map.get(new, "full_at", activity.full_at)
         })},
      else: {:ok, activity}
  end

  @doc """
  The change set row that sets an open activity's Enough at and Full at to `numbers`,
  `%{enough_at:, full_at:}`, alone: Apply a template's (#447). D4H gets no request.
  """
  def numbers_row(%Activity{} = activity, %{enough_at: enough_at, full_at: full_at}) do
    %ChangeSetRow{
      action: :update_activity,
      d4h_record_id: activity.d4h_activity_id,
      old_value: %{
        "kind" => activity.activity_kind,
        "enough_at" => activity.enough_at,
        "full_at" => activity.full_at
      },
      new_value: %{"enough_at" => enough_at, "full_at" => full_at}
    }
  end

  @doc "Sends numbers_row/2 and writes the numbers: `{:ok, activity}` or `{:error, text}`."
  def put_numbers(%Team{} = team, %User{} = user, %Activity{} = activity, numbers, now),
    do: apply_row(team, user, activity, numbers_row(activity, numbers), now)

  @doc """
  The change set row for the form's values, or `:unchanged`. `tag_ids` maps the team's
  tag titles to their D4H ids. An update names only the fields that differ. Custom
  fields have their own page, App.Operation.SaveCustomFields (#705).
  """
  def plan(nil, %ActivityFormViewModel{} = values, tag_ids, %Team{} = team) do
    hours_tag_ids = tag_ids_for(values.hours, [], tag_ids, Activity.hours_tags(team))

    new =
      values
      |> fields(team.timezone)
      |> Map.merge(%{"tag_ids" => hours_tag_ids, "full_team" => false, "shared" => false})
      |> Map.reject(fn {key, value} -> key in ["location" | @numbers] and is_nil(value) end)

    %ChangeSetRow{
      action: :create_activity,
      old_value: %{},
      new_value: Map.put(new, "kind", values.kind)
    }
  end

  def plan(%Activity{} = activity, %ActivityFormViewModel{} = values, tag_ids, %Team{} = team) do
    form = ActivityFormViewModel.from_activity(activity, team)
    old = fields(form, team.timezone)

    new =
      values
      |> fields(team.timezone)
      |> Map.reject(fn {key, value} -> old[key] == value end)
      |> drop_locked_description(activity)
      |> put_hours(values.hours != form.hours, activity, values, tag_ids, team)
      |> unless_locked(activity)
      |> put_tracking_number(activity)

    if new == %{},
      do: :unchanged,
      else: update_row(activity, Map.put(old, "hours", form.hours), new)
  end

  # The old description is the one the store had, before cleaning. The old hours choice
  # goes with the new one.
  defp update_row(activity, old, new) do
    old =
      old
      |> Map.take(Map.keys(new))
      |> Map.put("kind", activity.activity_kind)
      |> Map.replace("description", activity.description)

    %ChangeSetRow{
      action: :update_activity,
      d4h_record_id: activity.d4h_activity_id,
      old_value: old,
      new_value: new
    }
  end

  # Only the published flag changes on a locked activity.
  defp unless_locked(new, activity) do
    if Activity.locked?(activity),
      do: Map.take(new, ["published"]),
      else: new
  end

  # D4H refuses to publish an activity whose tracking number is null (409). An edit sends
  # only what changed, and a publish alone no PATCH, so a publish sends "" when the copy
  # has none; the copy can't tell null from "" (#766).
  defp put_tracking_number(%{"published" => true} = new, %Activity{tracking_number: number})
       when number in [nil, ""],
       do: Map.put_new(new, "tracking_number", "")

  defp put_tracking_number(new, _activity), do: new

  defp drop_locked_description(new, activity) do
    if ActivityFormViewModel.description_locked?(activity),
      do: Map.delete(new, "description"),
      else: new
  end

  defp put_hours(new, false = _changed?, _activity, _values, _tag_ids, _team), do: new

  defp put_hours(new, true, activity, values, tag_ids, team) do
    hours_tags = Activity.hours_tags(team)

    new
    |> Map.put("tag_ids", tag_ids_for(values.hours, activity.tags || [], tag_ids, hours_tags))
    |> Map.put("hours", values.hours)
  end

  defp fields(values, timezone) do
    %{
      "title" => values.title,
      "description" => Service.DescriptionHTML.clean(values.description),
      "place" => values.place,
      "location" => values.coordinate,
      "tracking_number" => values.tracking_number,
      "started_at" => utc(values.starts_at, timezone),
      "finished_at" => utc(values.ends_at, timezone),
      "published" => values.published,
      "enough_at" => values.enough_at,
      "full_at" => values.full_at
    }
  end

  # The activity's other tags, and the chosen hours tag. A tag the team lacks is left out.
  defp tag_ids_for(hours, current_titles, tag_ids, hours_tags) do
    chosen =
      case hours do
        "primary" -> [hours_tags.primary]
        "secondary" -> [hours_tags.secondary]
        "none" -> []
      end

    (current_titles -- [hours_tags.primary, hours_tags.secondary])
    |> Enum.concat(chosen)
    |> Enum.flat_map(&List.wrap(tag_ids[&1]))
    |> Enum.sort()
  end

  defp utc(nil, _timezone), do: nil

  defp utc(%NaiveDateTime{} = naive, timezone) do
    naive
    |> NaiveDateTime.to_date()
    |> Service.Convert.local_to_utc(
      naive |> NaiveDateTime.to_time() |> Time.truncate(:second),
      timezone
    )
    |> DateTime.to_iso8601()
  end
end
