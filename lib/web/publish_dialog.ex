defmodule Web.PublishDialog do
  @moduledoc """
  What Publish activity asks on an activity's page, as `/styles/confirm-dialog`. It always
  asks, since publishing locks the activity's attendance, travel, and fields. Attendance
  not sent or travel not set is a line in the question, with the page that fixes it as
  the blue button. An empty needed field stops it, with no way to go ahead
  (App.Operation.PublishActivity).
  """
  use Web, :html

  alias App.Model.Activity
  alias App.Model.AttendanceScan
  alias App.ViewData.ActivityTravel
  alias Service.Format

  @doc "The question for `activity`, which nothing stops: `ask/3` for `publish_dialog/1`."
  def ask(team, %Activity{} = activity, now) do
    travel = if Activity.travel?(team, activity), do: ActivityTravel.counts(activity, now)

    {:ask,
     %{
       not_sent: activity |> AttendanceScan.not_sent_kinds() |> length(),
       travel: travel || %{rows: 0, not_set: 0}
     }}
  end

  attr :team, :map, required: true
  attr :activity, :map, required: true
  attr :question, :any, required: true, doc: "ask/3's, or `{:missing, fields}`"

  # Each has its own id, so one that takes the other's place opens (AskDialog).
  def publish_dialog(%{question: {:missing, fields}} = assigns) do
    assigns = assign(assigns, fields: fields)

    ~H"""
    <.confirm_dialog
      id="activity-publish-missing"
      phx-hook="AskDialog"
      phx-mounted={JS.ignore_attributes(["open"])}
      data-cancel-event="publish-cancel"
      question={missing_question(@activity, @fields)}
      body={missing_body(@activity, @fields)}
      alt="Change fields"
      alt_href={
        ~p"/teams/#{@team}/activities/#{@activity.id}/fields/edit" <>
          "#" <> Web.Components.CustomFields.input_id(hd(@fields))
      }
      stop
    />
    """
  end

  def publish_dialog(%{question: {:ask, left}} = assigns) do
    assigns = assign(assigns, left: left, fix: fix(assigns.team, assigns.activity, left))

    ~H"""
    <.confirm_dialog
      id="activity-publish-dialog"
      phx-hook="AskDialog"
      phx-mounted={JS.ignore_attributes(["open"])}
      data-confirm-event="publish-confirmed"
      data-cancel-event="publish-cancel"
      question={"Publish #{@activity.title}?"}
      body="Its attendance, travel, and fields cannot be changed while it is published. Unpublish it to change them."
      list={left_lines(@left)}
      alt={@fix && elem(@fix, 0)}
      alt_href={@fix && elem(@fix, 1)}
      action="Publish activity"
      variant={if @fix, do: :default, else: :primary}
    />
    """
  end

  # Attendance goes first: sending it can add rows that need travel.
  defp fix(team, activity, %{not_sent: not_sent}) when not_sent > 0,
    do: {"Send attendance", ~p"/teams/#{team}/activities/#{activity.id}/attendance"}

  defp fix(team, activity, %{travel: %{not_set: not_set}}) when not_set > 0,
    do: {"Set travel", ~p"/teams/#{team}/activities/#{activity.id}/travel"}

  defp fix(_team, _activity, _left), do: nil

  @doc "A line for each thing left to do that publishing would lock. Pure."
  def left_lines(%{not_sent: not_sent, travel: %{rows: rows, not_set: not_set}}) do
    Enum.reject(
      [
        not_sent > 0 &&
          "Attendance recorded for #{Format.count(not_sent, one: "%d member", many: "%d members")} is not sent. It cannot be sent while the activity is published.",
        not_set > 0 &&
          "#{not_set} of #{Format.count(rows, one: "%d attendance row", many: "%d attendance rows")} #{if not_set == 1, do: "has", else: "have"} no travel set."
      ],
      &(!&1)
    )
  end

  @doc ~s("Missing hiker needs 1 more field". Pure.)
  def missing_question(activity, fields),
    do:
      "#{activity.title} needs #{Format.count(length(fields), one: "%d more field", many: "%d more fields")}"

  @named 3

  @doc "The empty fields by name, up to #{@named}, then a count, and why they matter. Pure."
  def missing_body(activity, fields) do
    {named, rest} = fields |> Enum.map(& &1.title) |> Enum.split(@named)
    names = Enum.concat(named, if(rest == [], do: [], else: ["#{length(rest)} more"]))
    {verb, them} = if length(fields) == 1, do: {"is", "it"}, else: {"are", "them"}

    "#{Format.and_list(names)} #{verb} empty. An #{activity.activity_kind} cannot be published without #{them}."
  end
end
