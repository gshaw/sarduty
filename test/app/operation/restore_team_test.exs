defmodule App.Operation.RestoreTeamTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.Team
  alias App.Operation.DeleteTeam
  alias App.Operation.LoadImage
  alias App.Operation.RestoreTeam
  alias App.Repo

  defp delete(team) do
    {:ok, %{snapshot: copy}} = DeleteTeam.purge(team, reason: :admin, snapshot: true)
    refute Repo.get(Team, team.id)
    copy
  end

  test "a restored team has every row it had, and shows its logo" do
    team = team_logo_fixture(team_fixture(), png_fixture(80, 40))
    activity = activity_fixture(team, %{tags: ["Rope", "É"]})
    attendance_fixture(activity, member_fixture(team))
    counts = DeleteTeam.row_counts(team)
    copy = delete(team)

    assert RestoreTeam.call(copy, team.id) == {:ok, counts}
    Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")

    restored = Repo.get!(Team, team.id)
    assert restored.logo_at == team.logo_at
    assert Repo.reload!(activity).tags == ["Rope", "É"]
    assert {:ok, _png} = LoadImage.own_logo(restored, :square)
  end

  test "refuses a team that signed up again, or a copy that isn't there" do
    team = team_fixture()
    copy = delete(team)
    team_fixture(%{subdomain: team.subdomain})

    assert RestoreTeam.call(copy, team.id) == {:error, "the team signed up again since"}

    assert RestoreTeam.call("public", team.id) ==
             {:error, "there is no copy of team #{team.id} called public"}
  end
end
