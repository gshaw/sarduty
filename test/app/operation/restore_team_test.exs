defmodule App.Operation.RestoreTeamTest do
  use ExUnit.Case, async: true

  alias App.Operation.RestoreTeam

  # The delete took the team's files from the file store, and the copy holds rows only.
  describe "restore_where/2, the rows a restore puts back" do
    test "a table that names no file comes back whole" do
      assert RestoreTeam.restore_where("activities", "team_id = 7") == "team_id = 7"
    end

    test "an activity's photos and their stars stay out" do
      assert RestoreTeam.restore_where("activity_photos", "team_id = 7") == nil
      assert RestoreTeam.restore_where("activity_photo_stars", "photo_id IN (1)") == nil
    end

    test "a draft with a stored PDF stays out, and one with none comes back" do
      assert RestoreTeam.restore_where("ai_drafts", "team_id = 7") ==
               "(team_id = 7) AND NOT (files_token IS NOT NULL)"
    end
  end
end
