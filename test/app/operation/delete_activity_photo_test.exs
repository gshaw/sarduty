defmodule App.Operation.DeleteActivityPhotoTest do
  use App.DataCase, async: true

  import App.AccountsFixtures
  import App.DataFixtures

  alias App.Operation.DeleteActivityPhoto

  # One activity photo deleted (#1032): the row and its three files, for good, and only
  # through its own team. A team admin deletes any, and whoever added one their own.
  @team_admin %{team_admin?: true}

  setup do
    team = team_fixture(%{activity_photos_enabled: true})
    activity = activity_fixture(team)
    adder = member_fixture(team)
    photo = activity_photo_fixture(activity, %{status: :accepted, member_id: adder.id})
    %{team: team, activity: activity, adder: adder, photo: photo}
  end

  defp files_gone?(photo),
    do: photo |> activity_photo_files() |> Enum.all?(&(&1 == {:error, :not_found}))

  defp files_kept?(photo),
    do: photo |> activity_photo_files() |> Enum.all?(&match?({:ok, _bytes}, &1))

  defp member(member), do: %{team_admin?: false, member: member, user: user_fixture()}

  test "the row and its files go, and another photo keeps its own", ctx do
    other = activity_photo_fixture(ctx.activity, %{status: :accepted})

    assert DeleteActivityPhoto.call(ctx.team, ctx.photo, @team_admin) == :ok

    assert Repo.reload(ctx.photo) == nil
    assert files_gone?(ctx.photo)

    assert Repo.reload(other)
    assert files_kept?(other)
  end

  test "a waiting photo goes the same way", ctx do
    waiting = activity_photo_fixture(ctx.activity)

    assert DeleteActivityPhoto.call(ctx.team, waiting, @team_admin) == :ok
    assert Repo.reload(waiting) == nil
    assert files_gone?(waiting)
  end

  test "whoever added a photo deletes their own, waiting or accepted", ctx do
    waiting = activity_photo_fixture(ctx.activity, %{member_id: ctx.adder.id})

    for photo <- [waiting, ctx.photo] do
      assert DeleteActivityPhoto.may?(photo, member(ctx.adder))
      assert DeleteActivityPhoto.call(ctx.team, photo, member(ctx.adder)) == :ok
      assert Repo.reload(photo) == nil
      assert files_gone?(photo)
    end
  end

  test "another member deletes nobody's photo", ctx do
    other = member(member_fixture(ctx.team))

    refute DeleteActivityPhoto.may?(ctx.photo, other)
    assert DeleteActivityPhoto.call(ctx.team, ctx.photo, other) == {:error, :not_yours}

    assert Repo.reload(ctx.photo)
    assert files_kept?(ctx.photo)
  end

  test "a team admin with no member row deletes the photo their login added", ctx do
    user = user_fixture()
    photo = activity_photo_fixture(ctx.activity, %{added_by_user_id: user.id})
    who = %{team_admin?: false, member: nil, user: user}

    assert DeleteActivityPhoto.may?(photo, who)
    refute DeleteActivityPhoto.may?(photo, %{who | user: user_fixture()})
  end

  test "another team's photo is never touched", ctx do
    other_team = team_fixture(%{activity_photos_enabled: true})

    assert DeleteActivityPhoto.call(other_team, ctx.photo, @team_admin) == :ok

    assert Repo.reload(ctx.photo)
    assert files_kept?(ctx.photo)
  end

  test "one that is gone already is done", ctx do
    assert DeleteActivityPhoto.call(ctx.team, ctx.photo, @team_admin) == :ok
    assert DeleteActivityPhoto.call(ctx.team, ctx.photo, @team_admin) == :ok
  end
end
