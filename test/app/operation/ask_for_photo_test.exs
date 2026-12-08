defmodule App.Operation.AskForPhotoTest do
  use App.DataCase, async: true
  use Oban.Testing, repo: App.Repo, engine: Oban.Engines.Lite

  import App.DataFixtures
  import Swoosh.TestAssertions

  alias App.Model.Member
  alias App.Model.PhotoAsk
  alias App.Operation.AddOwnPhoto
  alias App.Operation.AskForPhoto
  alias App.Operation.CheckMemberPhoto
  alias App.Worker.SendPhotoAskWorker

  @now ~U[2026-11-09 18:00:00.000000Z]

  defp member(id, name, attrs \\ %{}),
    do: struct(%Member{id: id, name: name, email: "m#{id}@example.com"}, attrs)

  describe "plan/4" do
    setup do
      members = [
        member(1, "Avery Chen", %{has_photo: true}),
        member(2, "Eli Haddad"),
        member(3, "Jordan Lee", %{email: nil}),
        member(4, "Riley Okafor"),
        member(5, "Sam Rivera"),
        member(6, "Team Phone", %{not_a_person: true}),
        member(7, "Blank Email", %{email: ""}),
        member(8, "Quinn Laval"),
        member(9, "Robin Tse", %{left_at: DateTime.add(@now, -30, :day)})
      ]

      # Riley asked 2 days ago, Quinn 23 days ago. Eli was asked 3 days ago and added a
      # photo the next day, which closed the ask.
      asked = %PhotoAsk{id: 9, member_id: 4, asked_at: DateTime.add(@now, -2, :day)}
      old = %PhotoAsk{id: 10, member_id: 8, asked_at: DateTime.add(@now, -23, :day)}

      answered = %PhotoAsk{
        id: 11,
        member_id: 2,
        asked_at: DateTime.add(@now, -3, :day),
        closed_at: DateTime.add(@now, -2, :day)
      }

      %{members: members, asks: [asked, old, answered], retiring: MapSet.new([5])}
    end

    test "a row for each member, in their order: who can be asked, and who was asked lately",
         %{members: members, asks: asks, retiring: retiring} do
      plan = AskForPhoto.plan(members, asks, retiring, @now)

      # A member with a photo is asked too, for a new one.
      assert Enum.map(plan, &{&1.member.name, &1.reason, &1.recent?}) == [
               {"Avery Chen", nil, false},
               {"Eli Haddad", nil, true},
               {"Jordan Lee", :no_email, false},
               {"Riley Okafor", nil, true},
               {"Sam Rivera", :retiring, false},
               {"Team Phone", :not_a_person, false},
               {"Blank Email", :no_email, false},
               {"Quinn Laval", nil, false},
               {"Robin Tse", :left, false}
             ]

      assert Enum.find(plan, &(&1.member.name == "Riley Okafor")).ask == hd(asks)

      # An answered ask is asked lately too, and is not the ask that moves.
      eli = Enum.find(plan, &(&1.member.name == "Eli Haddad"))
      assert eli.ask == nil
      assert eli.asked_at == DateTime.add(@now, -3, :day)

      assert plan |> AskForPhoto.askable() |> Enum.map(& &1.member.name) ==
               ["Avery Chen", "Eli Haddad", "Riley Okafor", "Quinn Laval"]
    end

    test "asked since: asked lately, and not named by the page's confirm",
         %{members: members, asks: asks, retiring: retiring} do
      rows = members |> AskForPhoto.plan(asks, retiring, @now) |> AskForPhoto.askable()

      assert rows |> AskForPhoto.asked_since([4]) |> Enum.map(& &1.member.name) == ["Eli Haddad"]
      assert AskForPhoto.asked_since(rows, [4, 2]) == []
    end

    test "recent means asked within the last 7 days" do
      refute AskForPhoto.recent?(nil, @now)
      assert @now |> DateTime.add(-6, :day) |> AskForPhoto.recent?(@now)
      refute @now |> DateTime.add(-7, :day) |> AskForPhoto.recent?(@now)
    end
  end

  describe "call/5" do
    setup do
      %{user: user, team: team} =
        user_with_team_fixture(%{team: %{name: "Coast Range SAR", member_photos_enabled: true}})

      Member
      |> Repo.get_by!(team_id: team.id, email: user.email)
      |> Ecto.Changeset.change(name: "Alex Chen")
      |> Repo.update!()

      riley = member_fixture(team, %{name: "Riley Okafor", has_photo: false})
      %{user: user, team: team, riley: riley}
    end

    test "the ask and its job go in together, with ids as the job's args", ctx do
      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, [ask]} = AskForPhoto.call(ctx.team, ctx.user, [ctx.riley.id], [], @now)

        assert %PhotoAsk{message: nil, declined: false, asked_at: @now, closed_at: nil} = ask
        assert ask.member_id == ctx.riley.id
        assert ask.asked_by_user_id == ctx.user.id
        assert ask.email_status == :queued
        assert_enqueued(worker: SendPhotoAskWorker, args: %{photo_ask_id: ask.id})
        assert [%{args: args}] = all_enqueued(worker: SendPhotoAskWorker)
        assert args == %{"photo_ask_id" => ask.id}
      end)
    end

    test "the email says who asked, with the Reply-To and the link to Add a photo for that member",
         ctx do
      assert {:ok, [ask]} = AskForPhoto.call(ctx.team, ctx.user, [ctx.riley.id], [], @now)

      assert_email_sent(fn email ->
        assert email.to == [{"Riley Okafor", ctx.riley.email}]
        assert email.from == {"SAR Duty", "noreply@sarduty.com"}
        assert email.reply_to == {"Coast Range SAR", ctx.user.email}
        assert email.subject == "Coast Range SAR needs a photo for your ID card"
        assert email.text_body =~ "Hi Riley Okafor,"

        assert email.text_body =~
                 "Coast Range SAR needs a new photo for your ID card. Take one with your phone: it takes a minute."

        assert email.text_body =~ "Alex Chen asked. A reply to this email goes to them."
        assert email.html_body =~ "Alex Chen asked. A reply to this email goes to them."
        assert email.text_body =~ "Coast Range SAR, through SAR Duty"

        [_all, token] = Regex.run(~r{Add a photo:\n\S+/photos/(\S+)}, email.text_body)
        assert email.html_body =~ "/photos/#{token}"
        assert {:ok, found} = Web.PhotoAskLinks.find_ask(token)
        assert found.id == ask.id
        assert found.member.id == ctx.riley.id
      end)

      assert Repo.reload!(ask).email_status == :sent
    end

    test "asking again moves the ask's date and sends another email", ctx do
      {:ok, [first]} = AskForPhoto.call(ctx.team, ctx.user, [ctx.riley.id], [], @now)
      later = DateTime.add(@now, 3, :day)
      {:ok, [again]} = AskForPhoto.call(ctx.team, ctx.user, [ctx.riley.id], [ctx.riley.id], later)

      assert again.id == first.id
      assert %PhotoAsk{asked_at: ^later} = Repo.reload!(again)
      assert [_one_row] = Repo.all(PhotoAsk)
      assert_email_sent(subject: "Coast Range SAR needs a photo for your ID card")
      assert_email_sent(subject: "Coast Range SAR needs a photo for your ID card")
    end

    test "a member asked since the page planned is not asked without the confirm's check",
         ctx do
      eli = member_fixture(ctx.team, %{name: "Eli Haddad", has_photo: false})
      {:ok, [first]} = AskForPhoto.call(ctx.team, ctx.user, [ctx.riley.id], [], @now)
      assert_email_sent()

      later = DateTime.add(@now, 1, :hour)

      assert {:error, {:asked_since, [%{member: %{name: "Riley Okafor"}}]}} =
               AskForPhoto.call(ctx.team, ctx.user, [ctx.riley.id, eli.id], [], later)

      assert_no_email_sent()
      assert [%PhotoAsk{asked_at: @now}] = Repo.all(PhotoAsk)
      assert first.member_id == ctx.riley.id
    end

    # The checked members of Members (#1030): the plan is made again from the ids, never
    # taken from the page.
    test "many: each member who can be asked, with a photo or not, and never another team's",
         ctx do
      eli = member_fixture(ctx.team, %{name: "Eli Haddad", has_photo: false})
      avery = member_fixture(ctx.team, %{name: "Avery Chen", has_photo: true})
      jordan = member_fixture(ctx.team, %{name: "Jordan Lee", has_photo: false, email: nil})
      phone = member_fixture(ctx.team, %{name: "Team Phone", not_a_person: true})

      gone =
        member_fixture(ctx.team, %{name: "Gone Member", left_at: DateTime.add(@now, -30, :day)})

      theirs = member_fixture(team_fixture(%{member_photos_enabled: true}))
      ids = Enum.map([eli, avery, jordan, phone, gone, theirs], & &1.id)

      assert {:ok, asks} = AskForPhoto.call(ctx.team, ctx.user, ids, [], @now)
      assert asks |> Enum.map(& &1.member_id) |> Enum.sort() == Enum.sort([eli.id, avery.id])

      assert {:ok, []} = AskForPhoto.call(ctx.team, ctx.user, [jordan.id, theirs.id], [], @now)
    end

    test "the job sends nothing for an ask that closed, or one already sent", ctx do
      {:ok, [ask]} = AskForPhoto.call(ctx.team, ctx.user, [ctx.riley.id], [], @now)
      assert_email_sent()

      # Already sent: a job that runs twice sends one email.
      assert AskForPhoto.deliver(ask.id, false, @now) == :ok
      assert_no_email_sent()

      PhotoAsk.close_for_member(ctx.riley, @now)
      assert {:cancel, _reason} = AskForPhoto.deliver(ask.id, false, @now)
      assert_no_email_sent()
    end

    test "the job sends nothing to a member who can no longer be asked", ctx do
      leavers = group_fixture(ctx.team)

      team =
        ctx.team
        |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id)
        |> Repo.update!()

      Oban.Testing.with_testing_mode(:manual, fn ->
        {:ok, [ask]} = AskForPhoto.call(team, ctx.user, [ctx.riley.id], [], @now)

        # Riley joins the Retiring group before the job runs.
        group_member_fixture(leavers, ctx.riley)

        assert {:cancel, _reason} = AskForPhoto.deliver(ask.id, false, @now)
        assert_no_email_sent()
        assert Repo.reload!(ask).email_status == :failed
      end)
    end

    test "after a decline, only a member who can be asked is asked for another", ctx do
      leavers = group_fixture(ctx.team)

      team =
        ctx.team
        |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id)
        |> Repo.update!()

      truck = member_fixture(team, %{name: "Truck 1", not_a_person: true})
      gone = member_fixture(team, %{name: "Robin Tse", left_at: DateTime.add(@now, -30, :day)})
      retiring = member_fixture(team, %{name: "Sam Rivera"})
      group_member_fixture(leavers, retiring)

      for member <- [truck, gone, retiring] do
        assert AskForPhoto.ask_after_decline(member, team, ctx.user, nil, @now) == nil
      end

      assert Repo.all(PhotoAsk) == []
      assert_no_email_sent()

      assert %PhotoAsk{declined: true} =
               AskForPhoto.ask_after_decline(ctx.riley, team, ctx.user, nil, @now)

      assert_email_sent()
    end

    test "a member adding their photo closes the ask, and so does one found in the team's records",
         ctx do
      {:ok, [ask]} = AskForPhoto.call(ctx.team, ctx.user, [ctx.riley.id], [], @now)
      assert AskForPhoto.open_for(ctx.team, ctx.riley, @now).asked_by == "Alex Chen"

      {:ok, taken} = 800 |> png_fixture(600) |> Service.MemberPhoto.prepare()
      {:ok, _waiting} = AddOwnPhoto.call(ctx.riley, taken, {0, %{x: 0.5, y: 0.5, side: 1.0}})

      assert Repo.reload!(ask).closed_at
      assert AskForPhoto.open_for(ctx.team, ctx.riley, @now) == nil

      # The night's check finds a photo added in the team's records.
      {:ok, [ask]} = AskForPhoto.call(ctx.team, ctx.user, [ctx.riley.id], [ctx.riley.id], @now)

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("image/png")
        |> Plug.Conn.send_resp(200, png_fixture(10, 10))
      end)

      ctx.riley |> Repo.preload(:team) |> CheckMemberPhoto.call()
      assert Repo.reload!(ask).closed_at
    end
  end

  # The Features tab asks everyone with no photo at once. A member with an open ask is
  # left out, so it has no exception to confirm.
  describe "load_missing/2 and ask_missing/4" do
    setup do
      %{user: user, team: team} = user_with_team_fixture(%{team: %{member_photos_enabled: true}})
      eli = member_fixture(team, %{name: "Eli Haddad", has_photo: false})
      riley = member_fixture(team, %{name: "Riley Okafor", has_photo: false})
      robin = member_fixture(team, %{name: "Robin Tse", has_photo: false, email: nil})
      waiting = member_fixture(team, %{name: "Avery Chen", has_photo: false})
      member_photo_fixture(waiting)
      member_fixture(team, %{name: "Sam Rivera", has_photo: true})

      member_fixture(team, %{
        name: "Old Timer",
        has_photo: false,
        left_at: ~U[2020-01-01 00:00:00Z]
      })

      member_fixture(team, %{name: "Truck 1", has_photo: false, not_a_person: true})
      {:ok, [_ask]} = AskForPhoto.call(team, user, [riley.id], [], @now)
      # Asked, then their photo came and went within the week.
      quinn = member_fixture(team, %{name: "Quinn Laval", has_photo: false})
      {:ok, [_ask]} = AskForPhoto.call(team, user, [quinn.id], [], DateTime.add(@now, -2, :day))
      PhotoAsk.close_for_member(quinn, DateTime.add(@now, -1, :day))
      %{user: user, team: team, eli: eli, riley: riley, robin: robin, quinn: quinn}
    end

    test "lists who has no photo and none waiting, and who of them it asks", ctx do
      plan = AskForPhoto.load_missing(ctx.team, @now)
      names = &Enum.map(&1, fn row -> row.member.name end)

      assert names.(plan.missing) == ["Eli Haddad", "Quinn Laval", "Riley Okafor", "Robin Tse"]
      assert names.(plan.asked) == ["Quinn Laval", "Riley Okafor"]
      assert names.(plan.to_ask) == ["Eli Haddad"]
      assert names.(plan.cannot) == ["Robin Tse"]
    end

    test "asks only who it still reaches, of the ids the page named", ctx do
      ids = [ctx.eli.id, ctx.riley.id, ctx.robin.id, ctx.quinn.id]
      assert {:ok, [ask]} = AskForPhoto.ask_missing(ctx.team, ctx.user, ids, @now)
      assert ask.member_id == ctx.eli.id
      assert {:ok, []} = AskForPhoto.ask_missing(ctx.team, ctx.user, ids, @now)

      # One the page did not name is not asked.
      late = member_fixture(ctx.team, %{name: "Jordan Lee", has_photo: false})
      assert {:ok, []} = AskForPhoto.ask_missing(ctx.team, ctx.user, ids, @now)
      assert {:ok, [_ask]} = AskForPhoto.ask_missing(ctx.team, ctx.user, [late.id], @now)
    end

    test "asks nobody once another team admin turned Member photos off", ctx do
      ctx.team |> Ecto.Changeset.change(member_photos_enabled: false) |> Repo.update!()

      assert {:error, :member_photos_off} =
               AskForPhoto.ask_missing(ctx.team, ctx.user, [ctx.eli.id], @now)

      refute Repo.get_by(PhotoAsk, member_id: ctx.eli.id)
    end
  end
end
