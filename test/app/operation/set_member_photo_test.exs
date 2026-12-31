defmodule App.Operation.SetMemberPhotoTest do
  # Not async: one test turns the file store off, which changes the app's config.
  use App.DataCase, async: false

  import App.DataFixtures
  import ExUnit.CaptureLog

  alias App.Adapter.FileStore
  alias App.Model.Member
  alias App.Operation.LoadImage
  alias App.Operation.SetMemberPhoto
  alias App.RecordsStub
  alias App.Repo

  @member %Member{id: 7, d4h_member_id: 70}

  test "a new photo's row records its size, never the image" do
    row = SetMemberPhoto.plan(@member, "jpeg bytes")
    assert {row.action, row.d4h_record_id, row.member_id} == {:set_member_photo, 70, 7}
    assert row.new_value == %{"size" => 10}
  end

  test "no photo removes it" do
    assert %{action: :remove_member_photo, d4h_record_id: 70} = SetMemberPhoto.plan(@member, nil)
  end

  test "a photo's time is now to the second, or a second after the last" do
    now = ~U[2026-12-31 10:00:00.700Z]
    assert SetMemberPhoto.changed_at(nil, now) == ~U[2026-12-31 10:00:00Z]
    assert SetMemberPhoto.changed_at(~U[2026-12-31 09:00:00Z], now) == ~U[2026-12-31 10:00:00Z]
    assert SetMemberPhoto.changed_at(~U[2026-12-31 10:00:00Z], now) == ~U[2026-12-31 10:00:01Z]
  end

  describe "call/5 and the copy (#110)" do
    setup do
      %{user: user, team: team} =
        records_team_with_user_fixture(%{
          d4h_access_key: "sdr_key",
          id_cards_enabled: false,
          member_photos_enabled: true
        })

      RecordsStub.stub(fn _method, _path, _body -> {200, RecordsStub.member_json(77)} end)
      member = member_fixture(team, %{has_photo: false})
      %{user: user, team: team, member: %{member | team: team}}
    end

    defp copy(member) do
      member = Repo.reload!(member)
      member |> Member.photo_copy_key(Member.photo_version(member)) |> FileStore.get()
    end

    defp copies(team) do
      {:ok, keys} = FileStore.keys(:teams, team.id, :photo_copy)
      keys
    end

    test "a photo set leaves its copy at the new time before it returns", ctx do
      assert :ok =
               SetMemberPhoto.call(ctx.team, ctx.member, png_fixture(800, 600), ctx.user, now())

      assert {:ok, png} = copy(ctx.member)
      assert png |> Image.from_binary!() |> Image.width() == 600
    end

    test "two photos set in one second leave two times, and the page shows the second", ctx do
      now = now()
      :ok = SetMemberPhoto.call(ctx.team, ctx.member, png_fixture(800, 600), ctx.user, now)
      first = Repo.reload!(ctx.member).photo_changed_at
      :ok = SetMemberPhoto.call(ctx.team, ctx.member, png_fixture(300, 300), ctx.user, now)
      second = Repo.reload!(ctx.member)

      assert DateTime.diff(second.photo_changed_at, first) == 1
      assert length(copies(ctx.team)) == 2
      page = %{second | team: ctx.team} |> LoadImage.page_photo() |> Image.from_binary!()
      assert Image.width(page) == 300
    end

    test "a photo removed deletes its copies", ctx do
      :ok = SetMemberPhoto.call(ctx.team, ctx.member, png_fixture(400, 400), ctx.user, now())
      :ok = SetMemberPhoto.call(ctx.team, ctx.member, nil, ctx.user, now())

      refute Repo.reload!(ctx.member).has_photo
      assert copies(ctx.team) == []
    end

    test "with the file store off it still sets the photo, and the page fetches it", ctx do
      :ok = SetMemberPhoto.call(ctx.team, ctx.member, png_fixture(400, 400), ctx.user, now())
      store = Application.get_env(:sarduty, FileStore)
      App.FileStoreOff.turn_off()

      photo = png_fixture(300, 300)

      assert {:ok, log} =
               with_log(fn ->
                 SetMemberPhoto.call(ctx.team, ctx.member, photo, ctx.user, now())
               end)

      assert log =~ "photo copy not saved"
      Application.put_env(:sarduty, FileStore, store)
      Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 200, png_fixture(200, 200)))
      member = %{Repo.reload!(ctx.member) | team: ctx.team}

      assert member |> LoadImage.page_photo() |> Image.from_binary!() |> Image.width() == 200
    end

    test "a photo removed after the switches went off still deletes its copies", ctx do
      :ok = SetMemberPhoto.call(ctx.team, ctx.member, png_fixture(400, 400), ctx.user, now())
      team = ctx.team |> Ecto.Changeset.change(member_photos_enabled: false) |> Repo.update!()
      :ok = SetMemberPhoto.call(team, ctx.member, nil, ctx.user, now())

      assert copies(team) == []
    end

    test "a team with ID cards and Member photos off keeps no copy", ctx do
      team = ctx.team |> Ecto.Changeset.change(member_photos_enabled: false) |> Repo.update!()
      :ok = SetMemberPhoto.call(team, ctx.member, png_fixture(400, 400), ctx.user, now())

      assert Repo.reload!(ctx.member).has_photo
      assert copies(team) == []
    end
  end

  defp now, do: DateTime.utc_now()
end
