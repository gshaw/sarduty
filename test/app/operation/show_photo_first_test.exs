defmodule App.Operation.ShowPhotoFirstTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.ActivityPhoto
  alias App.Operation.ShowPhotoFirst

  # Show first (#1032): the one photo a team admin picks to lead an activity's Overview.
  @now ~U[2026-11-04 18:00:00.000000Z]
  @team_admin %{team_admin?: true, member: nil}

  setup do
    team = team_fixture(%{activity_photos_enabled: true})
    activity = activity_fixture(team)

    %{
      team: team,
      activity: activity,
      first: activity_photo_fixture(activity, %{status: :accepted}),
      second: activity_photo_fixture(activity, %{status: :accepted}),
      third: activity_photo_fixture(activity, %{status: :accepted})
    }
  end

  defp order(activity),
    do: activity |> ActivityPhoto.for_activity(@team_admin) |> Enum.map(& &1.id)

  test "the photo leads its activity's photos", ctx do
    assert order(ctx.activity) == [ctx.first.id, ctx.second.id, ctx.third.id]

    assert {:ok, %ActivityPhoto{featured_at: @now}} = ShowPhotoFirst.call(ctx.third, @now)
    assert order(ctx.activity) == [ctx.third.id, ctx.first.id, ctx.second.id]
  end

  test "picking another moves it: one photo on an activity at most", ctx do
    {:ok, _photo} = ShowPhotoFirst.call(ctx.third, @now)
    {:ok, _photo} = ShowPhotoFirst.call(ctx.second, DateTime.add(@now, 60))

    assert Repo.reload!(ctx.third).featured_at == nil
    assert order(ctx.activity) == [ctx.second.id, ctx.first.id, ctx.third.id]
  end

  test "another activity's pick stays", ctx do
    elsewhere = activity_photo_fixture(activity_fixture(ctx.team), %{status: :accepted})
    {:ok, _photo} = ShowPhotoFirst.call(elsewhere, @now)
    {:ok, _photo} = ShowPhotoFirst.call(ctx.second, @now)

    assert Repo.reload!(elsewhere).featured_at == @now
  end

  test "a photo that waits is refused: the team does not see it yet", ctx do
    waiting = activity_photo_fixture(ctx.activity)

    assert ShowPhotoFirst.call(waiting, @now) == {:error, :waiting}
    assert Repo.reload!(waiting).featured_at == nil
  end
end
