defmodule App.Worker.DeletePhotoCopiesWorkerTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Adapter.FileStore
  alias App.Model.Member
  alias App.Operation.SyncD4HChanges
  alias App.Worker.DeletePhotoCopiesWorker

  defp copy!(team) do
    member = member_fixture(team)
    :ok = member |> Member.photo_copy_key(0) |> FileStore.put("png")
    team
  end

  defp copies(team) do
    {:ok, keys} = FileStore.keys(:teams, team.id, :photo_copy)
    keys
  end

  # Nothing keeps a copy current on a team with both off (#110), whether or not its
  # refresh works.
  test "deletes every copy of a team with ID cards and Member photos off, with no D4H call" do
    Req.Test.stub(App.Adapter.D4H, fn _conn -> flunk("D4H was called") end)
    off = copy!(team_fixture(%{id_cards_enabled: false}))
    demo = team_fixture(%{id_cards_enabled: false})
    demo_team_fixture(demo)
    copy!(demo)

    rejected = team_fixture(%{id_cards_enabled: false})
    SyncD4HChanges.record_key_rejected(rejected)
    copy!(rejected)

    photos = copy!(team_fixture(%{id_cards_enabled: false, member_photos_enabled: true}))
    cards = copy!(team_fixture())

    assert DeletePhotoCopiesWorker.perform(%Oban.Job{}) == :ok

    for team <- [off, demo, rejected], do: assert(copies(team) == [])
    for team <- [photos, cards], do: assert(length(copies(team)) == 1)
  end
end
