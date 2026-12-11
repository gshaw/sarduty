defmodule App.Model.Team.ToDoChangedTest do
  # Each SAR Duty-only change the Dashboard counts tells the team's open pages (#1183).
  # The operation runs in a task, as another browser's page would, since a page never
  # hears its own change.
  use App.DataCase

  import App.DataFixtures

  alias App.Model.Chore
  alias App.Model.Team
  alias App.Operation.AddOwnPhoto
  alias App.Operation.AskForPhoto
  alias App.Operation.DeclineMemberPhoto
  alias App.Operation.SaveCertificate
  alias App.Operation.SaveChore
  alias App.Operation.SaveSafetyReport
  alias App.Operation.SnoozeAttentionItem

  setup do
    %{team: team, member: member, user: user} = member_with_login_fixture()

    team =
      team
      |> Ecto.Changeset.change(safety_reports_enabled: true, member_photos_enabled: true)
      |> Repo.update!()

    today = Service.Period.today(DateTime.utc_now(), team.timezone)
    %{team: team, member: %{member | team: team}, user: user, today: today}
  end

  defp told(team, change) do
    Phoenix.PubSub.subscribe(App.PubSub, Team.topic(team.id))
    result = change |> Task.async() |> Task.await()
    Phoenix.PubSub.unsubscribe(App.PubSub, Team.topic(team.id))

    receive do
      :to_do_changed -> {:told, result}
    after
      0 -> {:quiet, result}
    end
  end

  defp chore_params(ctx, category) do
    %{
      "chore_category_id" => to_string(category.id),
      "description" => "Truck 1 wash",
      "date" => ctx.today |> Date.add(-1) |> Date.to_iso8601(),
      "time" => "1h"
    }
  end

  test "only a change that went through tells them", ctx do
    assert {:told, :ok} = told(ctx.team, fn -> Team.to_do_changed(:ok, ctx.team.id) end)
    assert {:told, {:ok, 1}} = told(ctx.team, fn -> Team.to_do_changed({:ok, 1}, ctx.team.id) end)

    assert {:quiet, {:error, :decided}} =
             told(ctx.team, fn -> Team.to_do_changed({:error, :decided}, ctx.team.id) end)
  end

  test "chores: logged, changed, deleted, accepted, and declined", ctx do
    category = chore_category_fixture(ctx.team)
    params = chore_params(ctx, category)
    now = DateTime.utc_now()

    assert {:told, {:ok, [logged]}} =
             told(ctx.team, fn ->
               SaveChore.log(ctx.team, ctx.member, [ctx.member], params, ctx.today, :member)
             end)

    assert {:told, {:ok, _changed}} =
             told(ctx.team, fn ->
               SaveChore.change_own(ctx.member, logged, %{"time" => "2h"}, ctx.today)
             end)

    assert {:told, :ok} = told(ctx.team, fn -> SaveChore.delete_own(ctx.member, logged) end)

    chore = chore_fixture(ctx.member, category)

    assert {:told, {:ok, _changed}} =
             told(ctx.team, fn ->
               SaveChore.change(ctx.team, chore, %{"time" => "2h"}, ctx.today)
             end)

    assert {:told, {:ok, 1}} =
             told(ctx.team, fn ->
               SaveChore.accept(ctx.team, [chore.id], ctx.user, now, member: nil)
             end)

    other = chore_fixture(ctx.member, category)

    assert {:told, {:ok, %Chore{status: :declined}}} =
             told(ctx.team, fn ->
               SaveChore.decline(ctx.team, other, "Not a chore.", ctx.user, now)
             end)

    assert {:told, {:ok, %Chore{status: :accepted}}} =
             told(ctx.team, fn ->
               SaveChore.accept_one(ctx.team, other, ctx.user, now, member: nil)
             end)

    assert {:quiet, {:error, :decided}} =
             told(ctx.team, fn ->
               SaveChore.change_own(ctx.member, other, %{"time" => "3h"}, ctx.today)
             end)
  end

  test "certificates: sent, deleted, and declined", ctx do
    qualification = qualification_fixture(ctx.team, %{title: "Standard First Aid"})

    params = %{
      "qualification_id" => to_string(qualification.id),
      "starts_on" => "2026-10-18"
    }

    file = %{bytes: png_fixture(40, 30), file_name: "scan.png"}

    assert {:told, {:ok, sent}} =
             told(ctx.team, fn -> SaveCertificate.send(ctx.member, params, file) end)

    assert {:told, :ok} = told(ctx.team, fn -> SaveCertificate.delete_own(ctx.member, sent) end)

    waiting = certificate_fixture(ctx.member, qualification)

    assert {:told, {:ok, _declined}} =
             told(ctx.team, fn ->
               SaveCertificate.decline(ctx.team, waiting, "Blurry.", ctx.user, DateTime.utc_now())
             end)
  end

  test "safety reports: written, deleted, and declined", ctx do
    category = safety_report_category_fixture(ctx.team)
    severity = safety_report_severity_fixture(ctx.team)
    activity = activity_fixture(ctx.team)

    params = %{
      "activity_id" => to_string(activity.id),
      "starts_at_local" => "2026-10-30T16:20",
      "d4h_category_id" => to_string(category.d4h_category_id),
      "d4h_severity_id" => to_string(severity.d4h_severity_id),
      "description" => "Twisted an ankle on the scree."
    }

    write = fn ->
      SaveSafetyReport.write(ctx.member, params, [], SaveSafetyReport.choices(ctx.team))
    end

    assert {:told, {:ok, first}} = told(ctx.team, write)
    assert {:told, :ok} = told(ctx.team, fn -> SaveSafetyReport.delete_own(ctx.member, first) end)

    {:told, {:ok, second}} = told(ctx.team, write)
    assert {:told, :ok} = told(ctx.team, fn -> SaveSafetyReport.delete(ctx.team, second) end)

    {:told, {:ok, third}} = told(ctx.team, write)

    assert {:told, {:ok, _declined}} =
             told(ctx.team, fn ->
               SaveSafetyReport.decline(
                 ctx.team,
                 third,
                 "A duplicate.",
                 ctx.user,
                 DateTime.utc_now()
               )
             end)
  end

  test "member photos: asked for, added, and declined", ctx do
    now = DateTime.utc_now()

    assert {:told, {:ok, [_ask]}} =
             told(ctx.team, fn ->
               AskForPhoto.call(ctx.team, ctx.user, [ctx.member.id], [], now)
             end)

    {:ok, taken} = 800 |> png_fixture(600) |> Service.MemberPhoto.prepare()
    placed = {0, %{x: 0.5, y: 0.5, side: 1.0}}

    assert {:told, {:ok, photo}} =
             told(ctx.team, fn -> AddOwnPhoto.call(ctx.member, taken, placed) end)

    assert {:told, {:ok, _declined}} =
             told(ctx.team, fn -> DeclineMemberPhoto.call(ctx.team, photo, nil, ctx.user, now) end)
  end

  test "Needs attention: snoozed and shown again", ctx do
    started_at = DateTime.utc_now() |> DateTime.add(-48, :hour) |> DateTime.truncate(:second)

    activity_fixture(ctx.team, %{
      started_at: started_at,
      finished_at: DateTime.add(started_at, 2, :hour),
      is_published: false
    })

    assert {:told, {:ok, _snooze}} =
             told(ctx.team, fn -> SnoozeAttentionItem.call(ctx.team, ctx.user, "drafts", :day) end)

    assert {:told, :ok} =
             told(ctx.team, fn -> SnoozeAttentionItem.show_again(ctx.team, "drafts") end)
  end

  # These write to D4H too; their tests stub it. Each tells the pages once it's done.
  @d4h_senders ~w(
    lib/app/operation/accept_certificate.ex
    lib/app/operation/accept_member_photo.ex
    lib/app/operation/send_chores.ex
    lib/app/operation/send_safety_report.ex
    lib/app/operation/set_member_photo.ex
  )

  test "the changes that go to D4H tell them too" do
    for path <- @d4h_senders, do: assert(File.read!(path) =~ "Team.to_do_changed(", path)
  end
end
