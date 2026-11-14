defmodule App.Operation.AskForPhoto do
  @moduledoc """
  A team admin asks a member for a photo (#1030), or everyone with no photo at once. The
  member gets an email whose button opens Add a photo with no login (Web.PhotoAskLinks),
  and the photo they add waits for a team admin, as any member's own does
  (App.Operation.AddOwnPhoto).

  plan/5 lists who can be asked, pure, and which start checked: anyone asked in the last
  7 days starts unchecked, so asking them again is a choice. call/6 plans again, and
  saves an ask per checked member (App.Model.PhotoAsk) and queues its email, in one
  transaction each. App.Worker.SendPhotoAskWorker sends each with deliver/3. The ask is
  open until the member's photo is added, by them or a team admin. Asking a member again
  moves their ask's date and sends another email. SAR Duty asks nobody by itself, and
  sends no reminders.
  """
  alias App.Accounts.User
  alias App.Mailer.PhotoAskMailer
  alias App.Model.Member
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

  @doc "Whether `ask`, open or nil, was made within the last #{@recent_days} days."
  def recent?(nil, _now), do: false
  def recent?(%{asked_at: asked_at}, now), do: DateTime.diff(now, asked_at, :day) < @recent_days

  @doc """
  Pure. The rows Ask for photos lists, from `members`, the team's open `asks`, and its
  retiring ids, in the members' order: `[%{member:, ask:, reason:, recent?:, checked?:}]`.

  `:everyone` lists the members with no photo. `:one` is a team admin picking the
  member, so it lists them with a photo too, for a new one. A member who is not a person
  or is retiring is never asked: `:everyone` leaves them out, and `:one` lists them with
  `reason`, `:not_a_person` or `:retiring`. A member with no email is listed with
  `reason: :no_email`. The rest have no reason and can be asked: `recent?` is an ask in
  the last #{@recent_days} days, and `checked?` is where the page starts. `:everyone`
  leaves a recent one unchecked; `:one` checks the member, who was picked.
  """
  def plan(members, asks, retiring_ids, scope, now) when scope in [:everyone, :one] do
    asks = Map.new(asks, &{&1.member_id, &1})

    for member <- members,
        listed?(member, retiring_ids, scope) do
      ask = asks[member.id]
      reason = reason(member, retiring_ids)
      recent? = recent?(ask, now)
      checked? = is_nil(reason) and (scope == :one or not recent?)
      %{member: member, ask: ask, reason: reason, recent?: recent?, checked?: checked?}
    end
  end

  defp listed?(_member, _retiring_ids, :one), do: true

  defp listed?(member, retiring_ids, :everyone),
    do: !member.has_photo and !member.not_a_person and !MapSet.member?(retiring_ids, member.id)

  defp reason(member, retiring_ids) do
    cond do
      member.not_a_person -> :not_a_person
      MapSet.member?(retiring_ids, member.id) -> :retiring
      member.email in [nil, ""] -> :no_email
      true -> nil
    end
  end

  @doc """
  The plan for `scope` as the team stands now: `:everyone`, its counted, current
  members, or one `%Member{}`.
  """
  def load_plan(%Team{} = team, :everyone, now) do
    team
    |> Member.get_all_counted(now)
    |> plan(PhotoAsk.open_for_team(team), Standing.retiring_ids(team), :everyone, now)
  end

  def load_plan(%Team{id: team_id} = team, %Member{team_id: team_id} = member, now) do
    asks = member |> PhotoAsk.open_for_member() |> List.wrap()
    plan([member], asks, Standing.retiring_ids(team), :one, now)
  end

  @doc """
  Asks the rows of the plan for `scope` the page starts checked, as call/6 does.
  """
  def call(%Team{} = team, %User{} = user, scope, message, now),
    do: call(team, user, scope, :checked, message, now)

  @doc """
  Asks the members of the plan for `scope` with an id in `member_ids`, or the rows it
  starts checked with `:checked`, from `user`, with their `message` or none. Only a row
  that can be asked is: the plan is made again, never taken from the page.
  `{:ok, asks}`, which is `[]` when there is nobody to ask, or
  `{:error, :message_too_long}`.
  """
  def call(%Team{} = team, %User{} = user, scope, member_ids, message, now) do
    message = Message.normalize(message)

    if Message.fits?(message) do
      rows = team |> load_plan(scope, now) |> Enum.filter(&wanted?(&1, member_ids))
      {:ok, Enum.map(rows, &ask(&1, team, user, message, now))}
    else
      {:error, :message_too_long}
    end
  end

  defp wanted?(%{checked?: checked?}, :checked), do: checked?

  defp wanted?(%{reason: nil, member: member}, member_ids) when is_list(member_ids),
    do: member.id in member_ids

  defp wanted?(_row, _member_ids), do: false

  @doc """
  Asks `member` for another photo after `user` declined theirs (#1028), with the
  decline's `message` or none: their open ask moved, or a new one, marked `declined` so
  its email says so, and the email queued. Call it inside the decline's transaction. A
  member with no email gets no ask, `nil`: the decline shows on their pages.
  """
  def ask_after_decline(%Member{} = member, %Team{} = team, %User{} = user, message, now) do
    if member.email not in [nil, ""] do
      open = PhotoAsk.open_for_member(member)
      ask(%{member: member, ask: open}, team, user, Message.normalize(message), now, true)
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
  that closed, or whose member has no email now, is `{:cancel, reason}`. One already
  sent sends nothing, so a job that runs twice sends one email.
  """
  def deliver(ask_id, last?, now) do
    case PhotoAsk.get_open(ask_id) do
      nil -> {:cancel, "no open ask"}
      %PhotoAsk{email_status: :queued} = ask -> send_email(ask, last?, now)
      %PhotoAsk{} -> :ok
    end
  end

  defp send_email(%PhotoAsk{member: %Member{email: email}} = ask, _last?, _now)
       when email in [nil, ""] do
    PhotoAsk.set_email_status!(ask, :failed)
    {:cancel, "the member has no email"}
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
  no current member has it. Nil when their login is gone. Takes any ask with its
  `asked_by_user` and `team`: an ask for an activity's photos too (#1034).
  """
  def asker(%{asked_by_user: nil}, _now), do: nil

  def asker(%{asked_by_user: user, team: %Team{} = team}, now),
    do: %{name: Member.name_for_user(team, user, now), email: user.email}

  @doc """
  The member's open ask as their pages show it, `%{ask:, asked_by:}` with who asked's
  name, or nil for none or with Photos off.
  """
  def open_for(%Team{} = team, %Member{} = member, now) do
    with true <- Team.photos?(team),
         %PhotoAsk{} = ask <- PhotoAsk.open_for_member(member) do
      asker = asker(%{ask | team: team}, now)
      %{ask: ask, asked_by: (asker && asker.name) || "A team admin"}
    else
      _none -> nil
    end
  end

  @doc "What a call/5 error says."
  def error_text(:message_too_long), do: Message.error_text()
end
