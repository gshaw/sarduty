defmodule App.Model.ActivityPhotoTest do
  use App.DataCase, async: true

  import App.AccountsFixtures
  import App.DataFixtures

  alias App.Model.ActivityPhoto

  # Who sees an activity's photo (#1032): an accepted one, everyone on the team; a
  # waiting one, team admins and the member who added it, and nobody else.
  setup do
    team = team_fixture(%{activity_photos_enabled: true})
    activity = activity_fixture(team, %{title: "Swiftwater training"})
    adder = member_fixture(team)
    other = member_fixture(team)

    %{
      team: team,
      activity: activity,
      adder: adder,
      other: other,
      waiting: activity_photo_fixture(activity, %{member_id: adder.id}),
      accepted: activity_photo_fixture(activity, %{member_id: adder.id, status: :accepted})
    }
  end

  defp ids(photos), do: Enum.map(photos, & &1.id)

  defp viewers(ctx) do
    %{
      team_admin: %{team_admin?: true, member: nil},
      adder: %{team_admin?: false, member: ctx.adder},
      other: %{team_admin?: false, member: ctx.other},
      nobody: %{team_admin?: false, member: nil}
    }
  end

  test "for_activity/2 lists a waiting photo only for a team admin and who added it", ctx do
    both = [ctx.waiting.id, ctx.accepted.id]
    viewers = viewers(ctx)

    assert ctx.activity |> ActivityPhoto.for_activity(viewers.team_admin) |> ids() == both
    assert ctx.activity |> ActivityPhoto.for_activity(viewers.adder) |> ids() == both
    assert ctx.activity |> ActivityPhoto.for_activity(viewers.other) |> ids() == [ctx.accepted.id]

    assert ctx.activity |> ActivityPhoto.for_activity(viewers.nobody) |> ids() == [
             ctx.accepted.id
           ]
  end

  test "for_activity/2 puts the photo shown first ahead, then the oldest added", ctx do
    newest = activity_photo_fixture(ctx.activity, %{status: :accepted})
    team_admin = viewers(ctx).team_admin

    assert ctx.activity |> ActivityPhoto.for_activity(team_admin) |> ids() ==
             [ctx.waiting.id, ctx.accepted.id, newest.id]

    newest
    |> Ecto.Changeset.change(featured_at: ~U[2026-11-04 18:00:00.000000Z])
    |> Repo.update!()

    assert ctx.activity |> ActivityPhoto.for_activity(team_admin) |> ids() ==
             [newest.id, ctx.waiting.id, ctx.accepted.id]
  end

  test "find_visible!/4 finds a waiting photo only for a team admin and who added it", ctx do
    viewers = viewers(ctx)
    find = &ActivityPhoto.find_visible!(ctx.team, ctx.activity.id, &1.id, &2)

    for viewer <- [viewers.team_admin, viewers.adder],
        do: assert(find.(ctx.waiting, viewer).id == ctx.waiting.id)

    for viewer <- [viewers.other, viewers.nobody] do
      assert_raise Ecto.NoResultsError, fn -> find.(ctx.waiting, viewer) end
      assert find.(ctx.accepted, viewer).id == ctx.accepted.id
    end
  end

  test "find_visible!/4 never finds another team's photo, or one on another activity", ctx do
    other_team = team_fixture(%{activity_photos_enabled: true})
    team_admin = viewers(ctx).team_admin

    assert_raise Ecto.NoResultsError, fn ->
      ActivityPhoto.find_visible!(other_team, ctx.activity.id, ctx.accepted.id, team_admin)
    end

    assert_raise Ecto.NoResultsError, fn ->
      other = activity_fixture(ctx.team)
      ActivityPhoto.find_visible!(ctx.team, other.id, ctx.accepted.id, team_admin)
    end
  end

  test "a deleted activity's photo is a team admin's only", ctx do
    ctx.activity |> Ecto.Changeset.change(deleted_at: ~U[2026-11-04 18:00:00Z]) |> Repo.update!()
    viewers = viewers(ctx)

    assert ActivityPhoto.find_visible!(
             ctx.team,
             ctx.activity.id,
             ctx.accepted.id,
             viewers.team_admin
           )

    assert_raise Ecto.NoResultsError, fn ->
      ActivityPhoto.find_visible!(ctx.team, ctx.activity.id, ctx.accepted.id, viewers.adder)
    end
  end

  # Never from an incident: an exercise the team's records turn into one keeps its
  # photos out of sight, for a team admin too.
  test "an activity that becomes an incident stops showing its photos", ctx do
    ctx.activity |> Ecto.Changeset.change(activity_kind: "incident") |> Repo.update!()
    team_admin = viewers(ctx).team_admin

    for photo <- [ctx.waiting, ctx.accepted] do
      assert_raise Ecto.NoResultsError, fn ->
        ActivityPhoto.find_visible!(ctx.team, ctx.activity.id, photo.id, team_admin)
      end
    end

    assert ActivityPhoto.waiting_by_activity(ctx.team) == []
  end

  test "waiting_by_activity/1: each activity with photos waiting, the oldest wait first", ctx do
    later = activity_fixture(ctx.team, %{title: "Rope rescue practice"})
    activity_photo_fixture(later)
    activity_photo_fixture(later)
    activity_photo_fixture(activity_fixture(ctx.team), %{status: :accepted})
    deleted = activity_fixture(ctx.team, %{deleted_at: ~U[2026-11-04 18:00:00Z]})
    activity_photo_fixture(deleted)
    activity_photo_fixture(activity_fixture(team_fixture()))

    # Never an accepted photo, a deleted activity's, or another team's.
    assert ActivityPhoto.waiting_by_activity(ctx.team) == [
             %{activity_id: ctx.activity.id, title: "Swiftwater training", count: 1},
             %{activity_id: later.id, title: "Rope rescue practice", count: 2}
           ]
  end

  test "waiting_among/3 keeps only this activity's waiting photos", ctx do
    elsewhere = activity_photo_fixture(activity_fixture(ctx.team))
    ids = [ctx.waiting.id, ctx.accepted.id, elsewhere.id]

    assert ctx.team |> ActivityPhoto.waiting_among(ctx.activity, ids) |> Repo.all() |> ids() ==
             [ctx.waiting.id]
  end

  test "own?/2: the member who added it, or the login of a team admin with no member row",
       ctx do
    user = user_fixture()
    by_login = %ActivityPhoto{member_id: nil, added_by_user_id: user.id}

    assert ActivityPhoto.own?(ctx.waiting, %{member: ctx.adder, user: user})
    refute ActivityPhoto.own?(ctx.waiting, %{member: ctx.other, user: user})
    refute ActivityPhoto.own?(ctx.waiting, %{member: nil, user: user})
    assert ActivityPhoto.own?(by_login, %{member: nil, user: user})
    refute ActivityPhoto.own?(by_login, %{member: nil, user: user_fixture()})
  end

  test "key/2 names each file under the team's prefix", ctx do
    assert ActivityPhoto.key(ctx.waiting, :tile) ==
             "teams/#{ctx.team.id}/activity-photos/#{ctx.waiting.file_token}/tile.jpg"

    keys = for size <- ActivityPhoto.sizes(), do: ActivityPhoto.key(ctx.waiting, size)
    assert length(Enum.uniq(keys)) == 3
  end
end
