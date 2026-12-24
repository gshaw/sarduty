defmodule App.Operation.PublishActivity do
  @moduledoc """
  A team admin publishes a finished draft, or unpublishes a published activity, from
  Actions on its page. It is the only way to: the forms that change an activity never
  touch its published flag, and publishing locks them.

  D4H and SAR Duty Records refuse an incident with a required field empty and an activity
  that has not finished, so check/3 stops both first, with the fields to name. publish/4
  runs it again on the activity as it is then, since the question can stay open while
  someone else changes it.
  """

  alias App.Accounts.User
  alias App.Model.Activity
  alias App.Model.ChangeSetRow
  alias App.Model.CustomField
  alias App.Model.Team
  alias App.Operation.ApplyEdit
  alias App.Repo

  @doc "stopped_by/3 with the team's fields for the activity's kind."
  def check(%Team{} = team, %Activity{} = activity, now),
    do: stopped_by(activity, CustomField.get_all(team.id, activity.activity_kind), now)

  @doc """
  What stops publishing `activity` at `now`: `:ok` for nothing, `{:missing, fields}` with
  the required fields left empty in the order Change fields lists them, or
  `{:error, text}`. Pure.
  """
  def stopped_by(%Activity{} = activity, fields, now) do
    cond do
      Activity.deleted?(activity) ->
        {:error, "This activity is deleted. Nothing can change on it."}

      Activity.locked?(activity) ->
        {:error, "This activity is published already."}

      not Activity.finished_draft?(activity, now) ->
        {:error, "Publish this activity once it has finished."}

      true ->
        case CustomField.missing(fields, activity) do
          [] -> :ok
          missing -> {:missing, missing}
        end
    end
  end

  @doc "`{:ok, activity}`, or check/3's stop, or `{:error, text}` when the service refused."
  def publish(%Team{} = team, %Activity{} = activity, %User{} = user, now) do
    activity = Activity.find!(team, activity.id)
    with :ok <- check(team, activity, now), do: apply_row(team, activity, user, true, now)
  end

  @doc "`{:ok, activity}` or `{:error, text}`."
  def unpublish(%Team{} = team, %Activity{} = activity, %User{} = user, now) do
    activity = Activity.find!(team, activity.id)

    cond do
      Activity.deleted?(activity) ->
        {:error, "This activity is deleted. Nothing can change on it."}

      not Activity.locked?(activity) ->
        {:error, "This activity is not published."}

      true ->
        apply_row(team, activity, user, false, now)
    end
  end

  @doc "The change set row that publishes the activity, or unpublishes it. Pure."
  def row(%Activity{} = activity, published?) do
    %ChangeSetRow{
      action: :update_activity,
      d4h_record_id: activity.d4h_activity_id,
      old_value: %{"kind" => activity.activity_kind, "published" => !published?},
      new_value: put_tracking_number(%{"published" => published?}, activity)
    }
  end

  # D4H refuses to publish an activity whose tracking number is null (409). The copy can't
  # tell null from "", so a publish sends "" when it has none (#766).
  defp put_tracking_number(%{"published" => true} = new, %Activity{tracking_number: number})
       when number in [nil, ""],
       do: Map.put(new, "tracking_number", "")

  defp put_tracking_number(new, _activity), do: new

  defp apply_row(team, activity, user, published?, now) do
    with {:ok, _d4h_id} <-
           ApplyEdit.call(team, user, row(activity, published?), now, activity_id: activity.id) do
      saved = put_published(Activity.find!(team, activity.id), published?)
      Activity.changed(saved)
      {:ok, saved}
    end
  end

  # The sync after the write copies the flag. When it failed, the page would still offer
  # what was just done.
  defp put_published(%Activity{is_published: published?} = activity, published?), do: activity

  defp put_published(activity, published?),
    do: activity |> Ecto.Changeset.change(is_published: published?) |> Repo.update!()
end
