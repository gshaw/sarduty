defmodule Service.LikeTest do
  use App.DataCase, async: true

  import App.DataFixtures
  import Ecto.Query
  import Service.Like, only: [like_any_case: 2]

  alias App.Model.Group
  alias Service.Like

  test "escape/1 matches what's typed, and wildcards/1 keeps % and _" do
    assert Like.escape("50%_a\\b") == "50\\%\\_a\\\\b"
    assert Like.wildcards("50%_a\\b") == "50%_a\\\\b"
  end

  test "like_any_case/2 matches in any case, an accented letter as itself, and a blank never" do
    team = team_fixture()
    for title <- ["Équipe Nord", "ROPE\\1", "rope 2"], do: group_fixture(team, %{title: title})

    found = fn pattern ->
      Group
      |> where([g], g.team_id == ^team.id and like_any_case(g.title, ^pattern))
      |> order_by([g], asc: g.id)
      |> select([g], g.title)
      |> Repo.all()
    end

    assert found.("%Rope%") == ["ROPE\\1", "rope 2"]
    assert found.("ÉQUIPE%") == ["Équipe Nord"]
    assert found.("%#{Like.escape("e\\1")}") == ["ROPE\\1"]
    assert found.("%#{Like.wildcards("e\\_")}") == ["ROPE\\1"]
    assert found.("%#{Like.escape("_")}%") == []
  end
end
