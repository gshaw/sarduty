defmodule App.Operation.SetMemberPhoto do
  @moduledoc """
  A team admin sets or removes a member's photo in the team's records, D4H or Records
  (#1028). One change set row through App.Operation.ApplyEdit. The row says only that the
  photo changed: the image goes to the team's records.

  The photo goes as a JPEG up to 2400 px with no metadata, the one size for every team:
  big enough for a print or a re-crop later, since the team's records keep it and SAR
  Duty doesn't. On a team that keeps copies (#110), SAR Duty keeps the page's square of
  it, saved before the row moves, so the new photo shows at once; passes read D4H's
  smaller PREVIEW size. Then `has_photo` is set with no download, the member's card goes
  to their phones again (RefreshMemberCard), and Every member gets a card makes theirs
  the moment a first photo is saved (#1012). A photo removed leaves a card already out.
  `photo_changed_at` moves, so pages load the new photo at once
  (Web.MemberPhoto.path/2).

  It all runs under the member's photo lock (CheckMemberPhoto.lock/2), so a photo check
  running at the same time never undoes it.
  """

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.Model.ChangeSetRow
  alias App.Model.Member
  alias App.Model.PhotoAsk
  alias App.Model.Team
  alias App.Operation.ApplyEdit
  alias App.Operation.CheckMemberPhoto
  alias App.Operation.IssueEveryMemberCard
  alias App.Operation.LoadImage
  alias App.Operation.RefreshMemberCard
  alias App.Repo

  @side 2400

  @doc "Sets the photo to `bytes`, or removes it for nil. `:ok` or `{:error, text}`."
  def call(%Team{} = team, %Member{team_id: team_id} = member, bytes, %User{} = user, now)
      when team_id == team.id do
    with {:ok, bytes} <- to_jpeg(bytes) do
      CheckMemberPhoto.lock(member, fn -> set(team, member, bytes, user, now) end)
    end
  end

  defp set(team, member, bytes, user, now) do
    changed_at = changed_at(Repo.reload!(member).photo_changed_at, now)

    with {:ok, _d4h_member_id} <-
           ApplyEdit.call(team, user, plan(member, bytes), now, photo: bytes) do
      keep_copy(team, member, bytes, changed_at)
      member = CheckMemberPhoto.store(member, bytes != nil, changed_at)
      # A photo set answers a team admin's ask for one (#1030).
      if bytes, do: PhotoAsk.close_for_member(member, now)
      RefreshMemberCard.resend(team, member, now)
      IssueEveryMemberCard.call(team, now)
      Team.to_do_changed(team.id)
    end
  end

  @doc """
  The photo's new time: `now` to the second, or a second after the last, so two photos
  set in one second never share a URL or a copy (#110).
  """
  def changed_at(nil, now), do: DateTime.truncate(now, :second)

  def changed_at(%DateTime{} = last, now) do
    now = DateTime.truncate(now, :second)
    next = DateTime.add(last, 1, :second)
    if DateTime.after?(now, last), do: now, else: next
  end

  # A copy that fails to save leaves none at the new time, so the page fetches it.
  defp keep_copy(team, member, bytes, changed_at) do
    cond do
      bytes == nil ->
        delete_copies(member)

      Team.keeps_photo_copies?(team) ->
        LoadImage.put_photo_copy(member, DateTime.to_unix(changed_at), bytes)

      true ->
        :ok
    end
  end

  defp delete_copies(member) do
    case FileStore.keys(:teams, member.team_id, :photo_copy) do
      {:ok, keys} ->
        keys
        |> Enum.filter(&match?({id, _version} when id == member.id, Member.photo_copy_of(&1)))
        |> FileStore.delete_later()

      # The next photo check deletes them.
      {:error, _reason} ->
        :ok
    end
  end

  def plan(%Member{} = member, nil) do
    %ChangeSetRow{
      action: :remove_member_photo,
      member_id: member.id,
      d4h_record_id: member.d4h_member_id,
      old_value: %{},
      new_value: %{}
    }
  end

  def plan(%Member{} = member, bytes) when is_binary(bytes) do
    %ChangeSetRow{
      action: :set_member_photo,
      member_id: member.id,
      d4h_record_id: member.d4h_member_id,
      old_value: %{},
      new_value: %{"size" => byte_size(bytes)}
    }
  end

  defp to_jpeg(nil), do: {:ok, nil}

  defp to_jpeg(bytes) do
    case Service.Image.jpeg(bytes, @side) do
      {:ok, jpeg} ->
        {:ok, jpeg}

      {:error, :too_many_pixels} ->
        {:error, "SAR Duty cannot read a photo this large. Select a smaller photo."}

      {:error, _reason} ->
        {:error, "SAR Duty cannot read this photo. Take another, or select one."}
    end
  end
end
