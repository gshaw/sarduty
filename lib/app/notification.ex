defmodule App.Notification do
  @moduledoc """
  The notifications (#847): emails SAR Duty sends team admins when a member sends the
  team something. Each kind has who gets it saved per team (App.Model.TeamNotification),
  and goes at once or in one email each morning. Pure: the kinds and their words.
  docs/notifications.md has the rules, and how to add a kind.
  """

  alias App.Model.Team

  @kinds [:get_help, :certificates, :chores, :safety_reports]

  @doc "Every kind, in the order the Notifications tab lists them."
  def kinds, do: @kinds

  @doc "The kinds `team` has: certificates, chores, and safety reports only with their feature on."
  def kinds(%Team{} = team), do: Enum.filter(@kinds, &on?(team, &1))

  @doc "Whether `team` has the feature `kind` tells about."
  def on?(%Team{}, :get_help), do: true
  def on?(%Team{} = team, :certificates), do: Team.certificates?(team)
  def on?(%Team{} = team, :chores), do: Team.chores?(team)
  def on?(%Team{} = team, :safety_reports), do: Team.safety_reports?(team)

  @doc "When it goes: `:at_once` or `:morning`."
  def timing(kind) when kind in [:get_help, :safety_reports], do: :at_once
  def timing(kind) when kind in [:certificates, :chores], do: :morning

  @doc "Its part of a URL: `get-help`, `certificates`, `chores`."
  def slug(kind) when kind in @kinds, do: kind |> Atom.to_string() |> String.replace("_", "-")

  @doc "The kind for a URL's slug, or nil."
  def from_slug(slug), do: Enum.find(@kinds, &(slug(&1) == slug))

  @doc """
  Who gets it while the team has saved nothing: safety reports go to every team admin
  (#841), since each one matters; the rest to nobody.
  """
  def starts(:safety_reports), do: :every
  def starts(_kind), do: :nobody

  @doc """
  Whether it goes to every team admin when none of the picks is one any more. Get help
  never does: its picks are the team contacts it lists.
  """
  def falls_back?(:get_help), do: false
  def falls_back?(_kind), do: true

  def name(:get_help), do: "Get help messages"
  def name(:certificates), do: "Certificates"
  def name(:chores), do: "Chores"
  def name(:safety_reports), do: "Safety reports"

  def heading(:get_help), do: "Who gets Get help messages"
  def heading(:certificates), do: "Who gets certificates"
  def heading(:chores), do: "Who gets chores"
  def heading(:safety_reports), do: "Who gets safety reports"

  def line(:get_help), do: "A member asks the team a question."

  def line(:certificates),
    do: "A member sends a certificate to accept. One email each morning."

  def line(:chores), do: "A member logs a chore to accept. One email each morning."

  def line(:safety_reports), do: "A member sends a safety report. One email each, at once."

  def about(:get_help),
    do:
      "An email when a member asks the team a question with Get help. Get help lists these people with their email and phone."

  def about(:certificates),
    do:
      "One email each morning, when members sent certificates the day before that still wait. It names each member. Never the file or their note."

  def about(:chores),
    do:
      "One email each morning, when members logged chores the day before that still wait. It names each member. Never what they did."

  def about(:safety_reports),
    do:
      "One email for each report, the moment a member sends it. It says who, the category, severity, and when. Never what happened."

  def nobody_hint(:get_help),
    do: "Get help lists no team contacts. Messages go to the SAR Duty site admins."

  def nobody_hint(:certificates),
    do: "The Dashboard lists waiting certificates for every team admin."

  def nobody_hint(:chores), do: "The Dashboard lists waiting chores for every team admin."

  def nobody_hint(:safety_reports),
    do: "The Dashboard lists waiting safety reports for every team admin."

  def nobody_line(:get_help), do: "Get help lists no team contacts."
  def nobody_line(_kind), do: "The Dashboard lists them."
end
