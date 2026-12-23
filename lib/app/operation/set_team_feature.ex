defmodule App.Operation.SetTeamFeature do
  @moduledoc """
  Turns one of a team's features on or off. A team admin does it on team settings'
  Features tab, where each switch saves when flipped.

  - `:member_logins` (#156). Off ends access at once: a member's next page is a 404,
    since every member page checks it.
  - `:chores` (#341) and `:certificates` (#493), which show only while member logins
    are on. Each keeps its value while member logins are off.
  - `:membership_letters` (#1260), which members get only while member logins and ID cards
    are on too. It keeps its value while either is off, and team admins don't need it.
  - `:travel` (#230), on incidents only (App.Model.Activity.travel?/2).
  - `:whiteboard` (#515). Once it's on, the page calls read_whiteboard/1, so its notes
    show at once and the page can say when D4H has the module off.
  - `:safety_reports` (#841), the same way with read_safety_reports/1. Never on a SAR
    Duty Records team, which has no reports. Turning it on presets the report fields
    already copied, before settings can save over them.
  - `:on_call` (#1267), for every team, which needs no member logins. The page turns it on
    with start_on_call/2, which takes the off call times D4H has first. The next sync
    sends D4H the rest. Off hides the page, stops the sending, and deletes nothing, here or
    in D4H.
  - `:member_photos` (#1028), which needs no member logins. Once it's on, the page calls
    check_photos/2, so Members knows who has one without waiting for the night's check.
  - `:files` (#1184), which needs no member logins: with them off, only team admins add
    files. Off hides every file and deletes none.
  - `:checklists` (#407), which needs no member logins: with them off, only team admins
    run checks. Off hides every checklist and check and deletes none.
  """

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.Event
  alias App.Model.SafetyReportField
  alias App.Model.Team
  alias App.Operation.CheckMemberPhoto
  alias App.Operation.RefreshD4HData.UpsertOffCallTimes
  alias App.Operation.RefreshD4HData.UpsertSafetyReports
  alias App.Operation.RefreshD4HData.UpsertWhiteboardNotes
  alias App.Repo

  require Logger

  @fields %{
    member_logins: :member_logins,
    chores: :chores_enabled,
    certificates: :certificates_enabled,
    membership_letters: :membership_letters_enabled,
    whiteboard: :whiteboard_enabled,
    safety_reports: :safety_reports_enabled,
    travel: :travel_enabled,
    member_photos: :member_photos_enabled,
    on_call: :on_call_enabled,
    files: :files_enabled,
    checklists: :checklists_enabled
  }

  def features, do: Map.keys(@fields)

  @doc "`{:ok, team}`."
  def call(%Team{} = team, feature, enabled, %User{} = user)
      when is_map_key(@fields, feature) and is_boolean(enabled) do
    {:ok, team} =
      Repo.transaction(fn ->
        team = team |> Ecto.Changeset.change([{@fields[feature], enabled}]) |> Repo.update!()
        {kind, data} = event(feature, enabled)
        Event.record!(kind, team_id: team.id, user_id: user.id, data: data)
        if feature == :safety_reports and enabled, do: SafetyReportField.preset(team.id)
        team
      end)

    {:ok, team}
  end

  defp event(:member_logins, true), do: {:member_logins_turned_on, %{}}
  defp event(:member_logins, false), do: {:member_logins_turned_off, %{}}
  defp event(feature, true), do: {:feature_turned_on, %{feature: feature}}
  defp event(feature, false), do: {:feature_turned_off, %{feature: feature}}

  @doc """
  Reads the whiteboard from D4H for a team that just turned it on, and returns the team
  with `d4h_whiteboard` as the read found it. A failed read leaves it as it was: the next
  sync or the night's refresh reads it.
  """
  def read_whiteboard(%Team{d4h_access_key: key} = team) when key not in [nil, ""] do
    team |> D4H.build_context_from_team() |> UpsertWhiteboardNotes.call(team)
  rescue
    error in D4H.Error ->
      Logger.warning("Whiteboard read failed for team #{team.id}: #{Exception.message(error)}")
      team
  end

  def read_whiteboard(team), do: team

  @doc """
  Checks who has a photo, for a team that just turned Member photos on (#1028). A team with ID
  cards has it from the night's check; any other team has never been asked. `:ok`.
  """
  def check_photos(%Team{d4h_access_key: key} = team, now) when key not in [nil, ""],
    do: CheckMemberPhoto.check_team(team, now)

  def check_photos(_team, _now), do: :ok

  @doc """
  Reads the safety reports from D4H for a team that just turned them on, and returns the
  team with `d4h_safety_reports` as the read found it. A failed read leaves it as it
  was: the next sync or the night's refresh reads it.
  """
  def read_safety_reports(%Team{d4h_access_key: key} = team) when key not in [nil, ""] do
    team |> D4H.build_context_from_team() |> UpsertSafetyReports.call(team)
  rescue
    error in D4H.Error ->
      Logger.warning(
        "Safety reports read failed for team #{team.id}: #{Exception.message(error)}"
      )

      team
  end

  def read_safety_reports(team), do: team

  @doc """
  Turns On call on (#1267), once SAR Duty has the off call times the team already has in
  D4H: a page without them says everyone is on call. A team D4H has said has on call off,
  and one on SAR Duty Records, is asked nothing. `{:error, text}` when a team with it on
  can't be read, and it stays off.
  """
  def start_on_call(%Team{} = team, %User{} = user) do
    if reads_on_call?(team),
      do: team |> read_off_call_times() |> started_on_call(team, user),
      else: call(team, :on_call, true, user)
  end

  @doc "Whether turning On call on reads D4H first, which takes a moment."
  def reads_on_call?(%Team{} = team), do: not D4H.records?(team) and team.d4h_on_call != false

  defp read_off_call_times(team) do
    team |> D4H.build_context_from_team() |> UpsertOffCallTimes.call(team)
  rescue
    error in [D4H.Error, Req.TransportError] -> {:error, error}
  end

  # D4H turned it off since the last night's ask, so there is nothing to copy.
  defp started_on_call(:off, team, user),
    do: %{team | d4h_on_call: false} |> call(:on_call, true, user)

  defp started_on_call({:ok, team}, _team, user), do: call(team, :on_call, true, user)

  # A key without the right, on a team D4H has never answered for. The night asks again.
  defp started_on_call({:refused, _error}, %Team{d4h_on_call: nil} = team, user),
    do: call(team, :on_call, true, user)

  defp started_on_call({no, error}, team, _user) when no in [:refused, :error],
    do: {:error, D4H.error_text(team, error)}
end
