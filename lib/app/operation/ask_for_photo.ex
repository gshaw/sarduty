defmodule App.Operation.AskForPhoto do
  @moduledoc """
  A team admin asks a member for a photo (#1030), from their ID card tab, or everyone
  with no photo at once, from the Features tab. The member gets an email whose button opens Change photo
  with no login (Web.PhotoAskLinks), and the photo they add waits for a team admin, as
  any member's own does (App.Operation.AddOwnPhoto).

  plan/4 says who of `members` can be asked, pure, and who was asked in the last 7 days,
  answered or not: asking them again is an exception the confirm waits on. call/5 plans
  again, and saves an ask per member it can ask (App.Model.PhotoAsk) and queues its
  email, in one transaction each. It asks nobody when someone asked one of them since
  the page planned, so the confirm never missed an exception. SendPhotoAskWorker sends
  each with deliver/3. A decline's ask and the job's send go by the same plan, so nobody
  it leaves out is emailed. The ask is open until the member's photo is added, by them
  or a team admin. Asking a member again moves their ask's date and sends another email.
  SAR Duty asks nobody by itself, and sends no reminders.
  """
  import Ecto.Query

  alias App.Accounts.User
  alias App.Mailer.PhotoAskMailer
  alias App.Model.Member
  alias App.Model.MemberPhoto
  alias App.Model.PhotoAsk
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Operation.CleanUpPhoto
  alias App.Repo
  alias App.Validate.Message
  alias App.Worker.SendPhotoAskWorker

  @recent_days 7

  @doc "How many days an ask stays recent: asking again within them is an exception."
  def recent_days, do: @recent_days

  @doc "Whether `asked_at`, a member's last ask or nil, is within the last #{@recent_days} days."
  def recent?(nil, _now), do: false
  def recent?(asked_at, now), do: DateTime.diff(now, asked_at, :day) < @recent_days

  @doc """
  Pure. A row for each of `members`, in their order, from the team's `asks`, open and
  answered, and its retiring ids: `[%{member:, ask:, asked_at:, reason:, recent?:}]`. A
  member with a photo is asked too, for a new one.

  `ask` is the member's open ask, which asking again moves, or nil. `asked_at` is when
  they were last asked, answered or not, and `recent?` whether that is in the last
  #{@recent_days} days. `reason` is why a member cannot be asked, `:not_a_person`,
  `:retiring`, `:left`, or `:no_email`, and nil for one who can.
  """
  def plan(members, asks, retiring_ids, now) do
    asks = Enum.group_by(asks, & &1.member_id)

    for member <- members do
      theirs = Map.get(asks, member.id, [])
      asked_at = theirs |> Enum.map(& &1.asked_at) |> Enum.max(DateTime, fn -> nil end)

      %{
        member: member,
        ask: Enum.find(theirs, &is_nil(&1.closed_at)),
        asked_at: asked_at,
        reason: reason(member, retiring_ids, now),
        recent?: recent?(asked_at, now)
      }
    end
  end

  defp reason(member, retiring_ids, now) do
    cond do
      member.not_a_person -> :not_a_person
      MapSet.member?(retiring_ids, member.id) -> :retiring
      not Member.current?(member, now) -> :left
      member.email in [nil, ""] -> :no_email
      true -> nil
    end
  end

  @doc "The plan for `members` of `team` as it stands now."
  def load_plan(%Team{} = team, members, now) when is_list(members) do
    asks = PhotoAsk.open_or_since(team, DateTime.add(now, -@recent_days, :day))
    plan(members, asks, Standing.retiring_ids(team), now)
  end

  @doc "The rows of a plan that can be asked."
  def askable(rows), do: Enum.filter(rows, &is_nil(&1.reason))

  @doc """
  Pure. The rows asked lately that the page's confirm did not name, where `acknowledged`
  is the ids of the members it did: someone else asked them since the page planned.
  """
  def asked_since(rows, acknowledged),
    do: Enum.filter(rows, &(&1.recent? and &1.member.id not in acknowledged))

  @doc """
  Asks the team's members with an id in `member_ids`, from `user`. Only a member who can
  be asked is: the plan is made again, never taken from the page. `{:ok, asks}`, which is
  `[]` when there is nobody to ask.

  `acknowledged` is the ids of the members the page's confirm said were asked lately,
  which its check box waited on. One asked lately that it did not name asks nobody,
  `{:error, {:asked_since, rows}}`, so the page plans again and its confirm says so.
  """
  def call(%Team{} = team, %User{} = user, member_ids, acknowledged, now)
      when is_list(member_ids) and is_list(acknowledged) do
    members =
      Member
      |> where([m], m.team_id == ^team.id and m.id in ^member_ids)
      |> order_by([m], asc: m.name, asc: m.id)
      |> Repo.all()

    rows = team |> load_plan(members, now) |> askable()

    case asked_since(rows, acknowledged) do
      [] -> Team.to_do_changed({:ok, Enum.map(rows, &ask(&1, team, user, nil, now))}, team.id)
      since -> {:error, {:asked_since, since}}
    end
  end

  @doc """
  Pure. The Features tab's ask, from the plan/4 rows of the members with no photo:
  `asked`, the rows with an open ask or one in the last #{@recent_days} days, which it
  leaves out, so it makes no exception; `to_ask`, the rest it can ask; and `cannot`, the
  rest it cannot, with why.
  """
  def missing(rows) do
    {asked, rest} = Enum.split_with(rows, &(&1.ask || &1.recent?))
    %{missing: rows, asked: asked, to_ask: askable(rest), cannot: Enum.filter(rest, & &1.reason)}
  end

  @doc """
  missing/1 for `team` as it stands now: its counted, current members with no photo at
  the last check and none waiting, by name. A photo that waits counts as added.
  """
  def load_missing(%Team{} = team, now) do
    members =
      Member
      |> where([m], m.team_id == ^team.id and not m.has_photo)
      |> where([m], m.id not in subquery(MemberPhoto.waiting_member_ids_query(team)))
      |> Member.counted_query()
      |> Member.current_query(now)
      |> order_by([m], m.name)
      |> Repo.all()

    team |> load_plan(members, now) |> missing()
  end

  @doc """
  Asks each member in `member_ids`, from `user`, whom the Features tab's ask still
  reaches: missing/1's `to_ask`, made again, never taken from the page. Someone asked
  since the page planned is left out, as the confirm said. `{:ok, asks}`, `[]` for
  none, or `{:error, :member_photos_off}` once another team admin turned it off.
  """
  def ask_missing(%Team{id: team_id}, %User{} = user, member_ids, now)
      when is_list(member_ids) do
    team = Repo.get!(Team, team_id)

    if Team.member_photos?(team) do
      %{to_ask: rows} = load_missing(team, now)

      {:ok,
       for(%{member: m} = row <- rows, m.id in member_ids, do: ask(row, team, user, nil, now))}
      |> Team.to_do_changed(team.id)
    else
      {:error, :member_photos_off}
    end
  end

  @doc """
  Asks `member` for another photo after `user` declined theirs (#1028), with the
  decline's `message` or none: their open ask moved, or a new one, marked `declined` so
  its email says so, and the email queued. Call it inside the decline's transaction. A
  member the plan cannot ask gets no ask, `nil`: one with no email sees the decline on
  their pages.
  """
  def ask_after_decline(%Member{} = member, %Team{} = team, %User{} = user, message, now) do
    open = PhotoAsk.open_for_member(member)

    case plan([member], List.wrap(open), Standing.retiring_ids(team), now) do
      [%{reason: nil} = row] -> ask(row, team, user, Message.normalize(message), now, true)
      [_not_asked] -> nil
    end
  end

  # The ask and its job commit together, or neither does.
  defp ask(%{member: member, ask: open}, team, user, message, now, declined? \\ false) do
    {:ok, ask} =
      Repo.transaction(fn ->
        ask =
          (open || %PhotoAsk{team_id: team.id, member_id: member.id})
          |> Ecto.Changeset.change(
            asked_by_user_id: user.id,
            message: message,
            declined: declined?,
            asked_at: now,
            email_status: :queued
          )
          |> Repo.insert_or_update!()

        SendPhotoAskWorker.enqueue(ask)
        ask
      end)

    ask
  end

  @doc """
  Emails one ask and marks it sent, for its job. A refusal is `{:error, reason}`, so the
  job tries again; on the `last?` attempt the ask's email is marked failed first. An ask
  that closed, or whose member the plan cannot ask now, is `{:cancel, reason}`. One
  already sent sends nothing, so a job that runs twice sends one email.
  """
  def deliver(ask_id, last?, now) do
    case PhotoAsk.get_open(ask_id) do
      nil -> {:cancel, "no open ask"}
      %PhotoAsk{email_status: :queued} = ask -> send_if_askable(ask, last?, now)
      %PhotoAsk{} -> :ok
    end
  end

  # The member may have left, started retiring, or lost their email since they were asked.
  defp send_if_askable(%PhotoAsk{member: member, team: team} = ask, last?, now) do
    case reason(member, Standing.retiring_ids(team), now) do
      nil ->
        send_email(ask, last?, now)

      reason ->
        PhotoAsk.set_email_status!(ask, :failed)
        {:cancel, "the member cannot be asked: #{reason}"}
    end
  end

  defp send_email(%PhotoAsk{member: member, team: team} = ask, last?, now) do
    url = Web.PhotoAskLinks.url(ask)
    clean_up? = CleanUpPhoto.available?()

    kind = if ask.declined, do: :declined, else: :ask

    case PhotoAskMailer.deliver(kind, member, team, asker(ask, now), ask.message, url, clean_up?) do
      {:ok, _sent} ->
        PhotoAsk.set_email_status!(ask, :sent)
        :ok

      {:error, error} ->
        if last?, do: PhotoAsk.set_email_status!(ask, :failed)
        {:error, error}
    end
  end

  @doc """
  Who asked, as `%{name:, email:}`: their member name on the team, or their email when
  no current member has it. Nil when their login is gone.
  """
  def asker(%PhotoAsk{asked_by_user: nil}, _now), do: nil

  def asker(%PhotoAsk{asked_by_user: user, team: %Team{} = team}, now),
    do: %{name: Member.name_for_user(team, user, now), email: user.email}

  @doc """
  The member's open ask as their pages show it, `%{ask:, asked_by:}` with who asked's
  name, or nil for none or with Member photos off.
  """
  def open_for(%Team{} = team, %Member{} = member, now) do
    with true <- Team.member_photos?(team),
         %PhotoAsk{} = ask <- PhotoAsk.open_for_member(member) do
      asker = asker(%{ask | team: team}, now)
      %{ask: ask, asked_by: (asker && asker.name) || "A team admin"}
    else
      _none -> nil
    end
  end
end
