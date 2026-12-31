defmodule App.Operation.CheckMemberPhotoTest do
  use App.DataCase, async: true

  import App.DataFixtures
  import ExUnit.CaptureLog

  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.Model.Member
  alias App.Operation.CheckMemberPhoto
  alias App.Operation.LoadImage
  alias App.Repo

  defp answer(status), do: Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, status, ""))

  # The team's records: `listed` is each member's photo document, `{member, updatedAt}`,
  # and `images` what each member's image request answers, by D4H id: bytes, a status,
  # or :timeout. `on_list` runs as the list is asked for.
  defp records(listed, images \\ %{}, on_list \\ fn -> :ok end) do
    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      path = conn.request_path

      cond do
        path =~ ~r{/documents$} ->
          send(test, :listed)
          on_list.()
          Req.Test.json(conn, %{"results" => documents(listed), "totalSize" => length(listed)})

        match = Regex.run(~r{/members/(\d+)/image$}, path) ->
          id = match |> List.last() |> String.to_integer()
          send(test, {:image, id})
          image(conn, Map.get(images, id, 204))
      end
    end)
  end

  defp documents(listed) do
    for {{member, updated_at}, n} <- Enum.with_index(listed, 1) do
      %{
        "id" => n,
        "updatedAt" => updated_at,
        "targetResource" => %{"resourceType" => "Member", "id" => member.d4h_member_id}
      }
    end
  end

  defp image(conn, :timeout), do: Req.Test.transport_error(conn, :timeout)
  defp image(_conn, :raise), do: raise("no connection left in the pool")
  defp image(conn, status) when is_integer(status), do: Plug.Conn.send_resp(conn, status, "")
  defp image(conn, bytes), do: Plug.Conn.send_resp(conn, 200, bytes)

  defp copy!(member, version, bytes \\ "png") do
    :ok = member |> Member.photo_copy_key(version) |> FileStore.put(bytes)
    member
  end

  defp copy(member, version), do: member |> Member.photo_copy_key(version) |> FileStore.get()

  defp copies(team) do
    {:ok, keys} = FileStore.keys(:teams, team.id, :photo_copy)
    Enum.sort(keys)
  end

  defp photos_team, do: team_fixture(%{id_cards_enabled: false, member_photos_enabled: true})

  defp check(team), do: CheckMemberPhoto.check_team(team, DateTime.utc_now())

  describe "call/2, one member's live check" do
    # D4H answers 204 for a member with no photo, Records 404.
    test "a 200 is a photo; a 204 or 404 is none" do
      member = team_fixture() |> member_fixture(%{has_photo: false}) |> Repo.preload(:team)

      for none <- [204, 404] do
        answer(200)
        member = CheckMemberPhoto.call(member)
        assert member.has_photo
        assert Repo.reload!(member).has_photo

        answer(none)
        refute CheckMemberPhoto.call(member).has_photo
        refute Repo.reload!(member).has_photo
      end
    end

    # A rate limit or an outage says nothing about the photo. 401 isn't retried, so it's quick.
    test "an answer other than 200, 204, or 404 keeps what was stored" do
      member = team_fixture() |> member_fixture() |> Repo.preload(:team)
      answer(401)

      assert capture_log(fn -> assert CheckMemberPhoto.call(member).has_photo end) =~
               "photo check failed: HTTP 401"

      assert Repo.reload!(member).has_photo
    end

    test "a request that gets no answer keeps what was stored" do
      member = team_fixture() |> member_fixture() |> Repo.preload(:team)
      Req.Test.stub(App.Adapter.D4H, &Req.Test.transport_error(&1, :timeout))

      assert capture_log(fn -> assert CheckMemberPhoto.call(member).has_photo end) =~
               "photo check failed"
    end

    # A photo removed gets a new time, so its URL changes; a member with none already
    # keeps theirs, so a declined photo's ask stays unanswered.
    test "a photo found removed moves its time; no photo for a member with none moves nothing" do
      set_at = ~U[2026-11-12 08:00:00Z]

      member =
        team_fixture()
        |> member_fixture(%{has_photo: false})
        |> Repo.preload(:team)
        |> CheckMemberPhoto.store(true, set_at)

      answer(404)
      CheckMemberPhoto.call(member)
      removed = Repo.reload!(member)
      refute removed.has_photo
      assert DateTime.after?(removed.photo_changed_at, set_at)

      CheckMemberPhoto.call(member)
      assert Repo.reload!(member).photo_changed_at == removed.photo_changed_at
    end

    # R14: a set that lands while the request waits wins.
    test "an answer that comes after SAR Duty set the photo leaves the set's row" do
      team = team_fixture()
      member = team |> member_fixture(%{has_photo: false}) |> Repo.preload(:team)
      set_at = ~U[2026-12-31 10:00:00Z]

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        CheckMemberPhoto.store(member, true, set_at)
        Plug.Conn.send_resp(conn, 204, "")
      end)

      assert %{has_photo: true, photo_changed_at: ^set_at} = CheckMemberPhoto.call(member)
      assert %{has_photo: true, photo_changed_at: ^set_at} = Repo.reload!(member)
    end
  end

  describe "plan/3" do
    defp member(id, has_photo, changed_at),
      do: %Member{
        id: id,
        d4h_member_id: id * 100,
        has_photo: has_photo,
        photo_changed_at: changed_at
      }

    defp doc(member, at), do: %D4H.Document{d4h_target_id: member.d4h_member_id, updated_at: at}
    defp key(id, version), do: "teams/1/photo-copy/#{id}-#{version}.png"

    @at ~U[2026-12-30 18:04:05.123Z]
    @second ~U[2026-12-30 18:04:05Z]
    @version DateTime.to_unix(@second)

    test "fetches a listed member with no photo, another time, or no copy at the time" do
      no_photo = member(1, false, nil)
      other_time = member(2, true, ~U[2026-01-01 00:00:00Z])
      no_copy = member(3, true, @second)
      docs = for m <- [no_photo, other_time, no_copy], do: doc(m, @at)
      old = key(2, DateTime.to_unix(~U[2026-01-01 00:00:00Z]))

      assert CheckMemberPhoto.plan([no_photo, other_time, no_copy], docs, [old]) == [
               {:fetch, no_photo, @second, [], []},
               {:fetch, other_time, @second, [old], []},
               {:fetch, no_copy, @second, [], []}
             ]
    end

    test "leaves a listed member whose time and copy match" do
      same = member(1, true, @second)
      assert CheckMemberPhoto.plan([same], [doc(same, @at)], [key(1, @version)]) == []
    end

    test "clears a member off the list who had a photo, and leaves one who had none" do
      had = member(1, true, @second)
      had_none = member(2, false, nil)

      assert CheckMemberPhoto.plan([had, had_none], [], [key(1, @version)]) ==
               [{:clear, had, [key(1, @version)]}]
    end

    test "deletes copies at an old time, of a member off the list, and of nobody the team has" do
      same = member(1, true, @second)
      off = member(2, false, nil)
      keys = [key(1, @version), key(1, 5), key(2, 7), key(9, 8), "teams/1/photo-copy/x.png"]

      assert [{:delete, ^same, [old]}, {:delete, ^off, [off_key]}, {:delete, nil, strays}] =
               CheckMemberPhoto.plan([same, off], [doc(same, @at)], keys)

      assert {old, off_key} == {key(1, 5), key(2, 7)}
      assert Enum.sort(strays) == Enum.sort([key(9, 8), "teams/1/photo-copy/x.png"])
    end

    # The copy the row serves now keeps serving while the fetch fails (R17).
    test "a fetch's keys to delete if it fails leave the copy the row serves" do
      changed_at = ~U[2026-01-01 00:00:00Z]
      member = member(1, true, changed_at)
      served = key(1, DateTime.to_unix(changed_at))

      assert [{:fetch, ^member, @second, [^served, old], [old]}] =
               CheckMemberPhoto.plan([member], [doc(member, @at)], [served, key(1, 3)])

      assert old == key(1, 3)
    end
  end

  describe "check_team/2" do
    test "a photo changed in the team's records is copied at its new time, and the old copy goes (DW6)" do
      team = photos_team()
      old_at = ~U[2026-12-01 09:00:00Z]

      member =
        team |> member_fixture() |> CheckMemberPhoto.store(true, old_at)

      copy!(member, Member.photo_version(member))

      old_path = Web.MemberPhoto.path(team, member)

      records([{member, "2026-12-30T18:04:05.123Z"}], %{
        member.d4h_member_id => png_fixture(640, 480)
      })

      check(team)

      member = Repo.reload!(member)
      assert member.photo_changed_at == ~U[2026-12-30 18:04:05Z]
      assert Web.MemberPhoto.path(team, member) != old_path
      assert {:ok, png} = copy(member, Member.photo_version(member))
      assert png |> Image.from_binary!() |> Image.width() == 480
      assert copies(team) == [Member.photo_copy_key(member, Member.photo_version(member))]
    end

    test "a photo removed in the team's records clears it and its copies (DW7)" do
      team = photos_team()
      member = team |> member_fixture() |> CheckMemberPhoto.store(true, ~U[2026-12-01 09:00:00Z])
      copy!(member, Member.photo_version(member))
      old_path = Web.MemberPhoto.path(team, member)
      records([])

      check(team)

      member = Repo.reload!(member)
      refute member.has_photo
      assert Web.MemberPhoto.path(team, member) != old_path
      assert copies(team) == []
      assert LoadImage.page_photo(%{member | team: team}) == nil
    end

    test "a list that fails or gets no answer changes nothing and doesn't raise (DW8)" do
      team = photos_team()
      member = team |> member_fixture() |> CheckMemberPhoto.store(true, ~U[2026-12-01 09:00:00Z])
      copy!(member, Member.photo_version(member))
      gone = team |> member_fixture(%{has_photo: false}) |> copy!(5)

      for failure <- [&Plug.Conn.send_resp(&1, 500, ""), &Req.Test.transport_error(&1, :timeout)] do
        Req.Test.stub(App.Adapter.D4H, failure)
        assert capture_log(fn -> assert check(team) == :ok end) =~ "list failed"
        assert Repo.reload!(member).has_photo
        assert Repo.reload!(member).photo_changed_at == member.photo_changed_at
        assert length(copies(team)) == 2
      end

      assert gone
    end

    test "one member's image that fails leaves them and their copy, and another is fetched (DW8)" do
      team = photos_team()

      for failure <- [500, :timeout, :raise] do
        fetched = member_fixture(team, %{has_photo: false})

        failing =
          team |> member_fixture() |> CheckMemberPhoto.store(true, ~U[2026-12-01 09:00:00Z])

        copy!(failing, Member.photo_version(failing), "old copy")

        records(
          [{failing, "2026-12-30T18:04:05Z"}, {fetched, "2026-12-30T18:04:05Z"}],
          %{failing.d4h_member_id => failure, fetched.d4h_member_id => png_fixture(100, 100)}
        )

        assert capture_log(fn -> check(team) end) =~ "not copied"

        failing = Repo.reload!(failing)
        assert failing.photo_changed_at == ~U[2026-12-01 09:00:00Z]
        assert LoadImage.page_photo(%{failing | team: team}) == "old copy"

        assert %{has_photo: true, photo_changed_at: ~U[2026-12-30 18:04:05Z]} =
                 Repo.reload!(fetched)
      end
    end

    # A card that went out with the placeholder gets the photo on the phones. The pass
    # marked changed is what makes phones fetch it (RefreshMemberCard); the push itself
    # is tested with Refresh ID card.
    test "refreshes the card of a holder whose first photo it finds (DW9)" do
      team = team_fixture(%{id_cards_enabled: true})
      found = member_fixture(team, %{has_photo: false})
      found_card = member_card_fixture(found)
      had = team |> member_fixture() |> CheckMemberPhoto.store(true, ~U[2026-12-30 18:04:05Z])
      copy!(had, Member.photo_version(had))
      had_card = member_card_fixture(had)
      png = png_fixture(100, 100)

      records(
        [{found, "2026-12-30T18:04:05Z"}, {had, "2026-12-30T18:04:05Z"}],
        %{found.d4h_member_id => png}
      )

      check(team)

      assert Repo.reload!(found).has_photo
      assert Repo.reload!(found_card).pass_updated_at != found_card.pass_updated_at
      assert Repo.reload!(had_card).pass_updated_at == had_card.pass_updated_at
      had_id = had.d4h_member_id
      refute_received {:image, ^had_id}
    end

    test "the first check after release copies a photo whose time matches but has no copy (DW13)" do
      team = photos_team()
      member = team |> member_fixture() |> CheckMemberPhoto.store(true, ~U[2026-12-30 18:04:05Z])

      records([{member, "2026-12-30T18:04:05Z"}], %{member.d4h_member_id => png_fixture(100, 100)})

      check(team)

      assert_received {:image, _id}
      assert {:ok, _png} = copy(member, Member.photo_version(member))
    end

    # R11: every member of the team, not only counted, current ones.
    test "covers every member, a retired one too, on a team with ID cards or Member photos" do
      for team <- [team_fixture(), photos_team()] do
        retired = member_fixture(team, %{left_at: ~U[2020-01-01 00:00:00Z]})
        records([])

        check(team)

        refute Repo.reload!(retired).has_photo
      end
    end

    test "does nothing for a team with ID cards and Member photos off" do
      team = team_fixture(%{id_cards_enabled: false})
      member = member_fixture(team)
      records([])

      check(team)

      refute_received :listed
      assert Repo.reload!(member).has_photo
    end

    # DW16: the list is read after the rows, so a stub that sets the photo when the list
    # is asked for, as SetMemberPhoto would, stands in for a set while the check runs. A
    # check that read the list before the rows fails it.
    test "a photo SAR Duty sets while the check runs is never undone" do
      team = photos_team()
      set_at = ~U[2026-12-31 12:00:00Z]
      set_version = DateTime.to_unix(set_at)
      had_none = member_fixture(team, %{has_photo: false})
      had = team |> member_fixture() |> CheckMemberPhoto.store(true, ~U[2026-12-01 09:00:00Z])
      # A photo from before #1028 has no time.
      legacy = member_fixture(team)

      set = fn member ->
        CheckMemberPhoto.lock(member, fn ->
          copy!(member, set_version, "set copy")
          CheckMemberPhoto.store(member, true, set_at)
        end)
      end

      # had_none is listed with no photo stored, so it would be fetched; had is off the
      # list with a photo, so it would be cleared.
      records(
        [{had_none, "2026-12-30T18:04:05Z"}],
        %{had_none.d4h_member_id => png_fixture(100, 100)},
        fn -> Enum.each([had_none, had, legacy], set) end
      )

      check(team)

      for member <- [had_none, had, legacy] do
        assert %{has_photo: true, photo_changed_at: ^set_at} = Repo.reload!(member)
        assert copy(member, set_version) == {:ok, "set copy"}
      end
    end
  end
end
