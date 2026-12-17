defmodule App.Operation.LoadImageTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Adapter.FileStore
  alias App.Model.Team
  alias App.Operation.LoadImage
  alias App.SampleRepo

  # Both databases number their teams from 1.
  test "a sample team never reads the real team's logo at its id" do
    sample = SampleRepo.team()
    key = Team.logo_key(sample)
    :ok = FileStore.put(key, png_fixture(80, 40))
    on_exit(fn -> FileStore.delete(key) end)

    refute Team.has_logo?(sample)
    assert LoadImage.own_logo(sample, :square) == :error
    assert LoadImage.logo(sample, :square) == LoadImage.sarduty_logo(:square)
  end

  test "a logo that won't decode gives SAR Duty's" do
    team = team_logo_fixture(team_fixture(), "not an image")
    assert LoadImage.logo(team, :icon) == LoadImage.sarduty_logo(:icon)
  end
end
