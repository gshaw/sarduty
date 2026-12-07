defmodule Web.Settings.SafetyReportsLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.SafetyReportField
  alias App.Operation.SetTeamFeature
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    %{conn: log_in_user(conn, user), team: team, user: user}
  end

  defp report_field(team, attrs),
    do: custom_field_fixture(team, Map.merge(%{target: "safety_report"}, attrs))

  test "a tab while safety reports are on", %{conn: conn, team: team} do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings")
    refute has_element?(lv, "a", "Safety reports")

    assert_raise Web.Status.NotFound, fn ->
      live(conn, ~p"/teams/#{team}/settings/safety-reports")
    end

    team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings")
    assert has_element?(lv, "a[href='/teams/#{team.subdomain}/settings/safety-reports']")
  end

  test "turning reports on presets the fields already copied", %{team: team, user: user} do
    compiled = report_field(team, %{title: "Report compiled by", required: true})
    {:ok, team} = SetTeamFeature.call(team, :safety_reports, true, user)
    assert Repo.reload!(compiled).filled_by == :reporter_name
    assert team.safety_reports_enabled
  end

  test "sets who fills in each field, with BCSARA's six preset", %{conn: conn, team: team} do
    team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    position = report_field(team, %{title: "Position of person who compiled the report"})
    compiled = report_field(team, %{title: "Report compiled by", required: true})
    form7 = report_field(team, %{title: "Was a WorkSafe BC form 7 completed?", required: true})
    hint = report_field(team, %{title: "Type of incident", restricted: true})
    SafetyReportField.preset(team.id)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings/safety-reports")

    assert has_element?(
             lv,
             "#safety-report-field-#{compiled.id} option[value='reporter_name'][selected]"
           )

    assert has_element?(
             lv,
             "#safety-report-field-#{form7.id} option[value='team_admin'][selected]"
           )

    refute has_element?(lv, "#safety-report-field-#{form7.id} option[value='nobody']")
    refute has_element?(lv, "#safety-report-field-#{hint.id} option[value='reporter']")
    assert has_element?(lv, "label[for='safety-report-field-#{form7.id}']", "Needed to accept")

    lv
    |> form("#safety-report-fields-form",
      filled_by: %{
        "#{position.id}" => "reporter",
        "#{hint.id}" => "nobody"
      }
    )
    |> render_submit()

    assert render(lv) =~ "Saved who fills in each field."
    assert Repo.reload!(position).filled_by == :reporter
    assert Repo.reload!(hint).filled_by == :nobody
    assert Repo.reload!(compiled).filled_by == :reporter_name
    assert Repo.reload!(form7).filled_by == :team_admin

    html = render_submit(lv, "save", %{"filled_by" => %{"#{form7.id}" => "nobody"}})
    assert html =~ "Was a WorkSafe BC form 7 completed? is needed to accept"
    assert Repo.reload!(form7).filled_by == :team_admin
  end
end
