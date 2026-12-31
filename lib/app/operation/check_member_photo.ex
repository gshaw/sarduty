defmodule App.Operation.CheckMemberPhoto do
  @moduledoc """
  Whether the team's records have a photo of the member (#1012), stored as
  `members.has_photo`, which an ID card needs, and the copy of each photo SAR Duty keeps
  so a page of photos never calls D4H (#110).

  The team's check (`check_team/2`) reads one list, every member's profile photo
  document, and fetches only the photos whose `updatedAt` moved or that have no copy. It
  runs after every sync that works and the nightly refresh, for a team that keeps copies
  (Team.keeps_photo_copies?/1).

  One member's live check (`call/2`) is one image request, where a 200 is a photo and a
  204 or 404 is none: D4H answers 204 with no body for a member with no photo (checked on
  South Fraser, 2026-11-11), Records 404. Any other answer keeps what was stored. It runs
  before Issue, Replace, and Refresh ID card, and as Change photo opens (#1028).

  Every write to a member's photo row runs under their photo lock (`lock/2`), which
  App.Operation.SetMemberPhoto takes too, and reads the row again first: a photo SAR Duty
  sets while a check runs is never undone.
  """

  import Ecto.Query, only: [where: 3]

  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.Lock
  alias App.Model.Member
  alias App.Model.MemberCard
  alias App.Model.PhotoAsk
  alias App.Model.Team
  alias App.Operation.LoadImage
  alias App.Operation.RefreshMemberCard
  alias App.Repo

  require Logger

  @doc """
  Checks one member and stores the answer, and returns the member with `has_photo` up to
  date. A request that got no answer, or an answer other than 200, 204, or 404, keeps
  what was stored. `d4h` defaults to the team's context. Expects the member with `:team`
  preloaded when no context is given.
  """
  def call(%Member{} = member, d4h \\ nil) do
    d4h = d4h || D4H.build_context_from_team(member.team)
    before = Repo.reload!(member)

    case request(d4h, member) do
      :unknown -> photo_fields(member, before)
      found -> lock(member, fn -> store_answer(member, before, found) end)
    end
  end

  defp request(d4h, member) do
    case D4H.fetch_member_image(d4h, member.d4h_member_id) do
      {:ok, _image, _filename} ->
        :photo

      {:error, %{status: status}} when status in [204, 404] ->
        :none

      # A rate limit or an outage says nothing about the photo.
      {:error, response} ->
        Logger.warning("photo check failed: HTTP #{response.status}")
        :unknown
    end
  rescue
    error in Req.TransportError ->
      Logger.warning("photo check failed: #{Exception.message(error)}")
      :unknown
  end

  defp store_answer(member, before, found) do
    row = Repo.reload!(member)

    cond do
      moved?(row, before) ->
        photo_fields(member, row)

      found == :photo and not row.has_photo ->
        # A photo where there was none, added in the team's records, answers an ask for
        # one (#1030).
        PhotoAsk.close_for_member(row, DateTime.utc_now())
        store(member, true)

      found == :none and row.has_photo ->
        # A new time, so a browser that cached the photo stops showing it.
        store(member, false, DateTime.utc_now())

      true ->
        photo_fields(member, row)
    end
  end

  @doc """
  The team's check (#110), for a team that keeps copies: lists the team's copies, reads
  its members, then lists every member's photo in the team's records, in that order, and
  puts right whatever differs (`plan/3`). A card holder with a photo where there was none
  gets their card refreshed (RefreshMemberCard), so the placeholder leaves their phones.
  A list that fails changes nothing, and it never raises for one: the sync carries on.
  `:ok`.
  """
  def check_team(%Team{} = team, now) do
    if Team.keeps_photo_copies?(team), do: check(team, now)
    :ok
  end

  @doc """
  For a switch that starts the team keeping copies, ID cards or Member photos: the check
  on the team as it will be, run before the switch is saved, so `has_photo` is current
  when pages start reading the copies (#110). A check that fails leaves it to the next
  sync. `:ok`.
  """
  def check_turning_on(%Team{} = was, %Team{d4h_access_key: key} = will_be, now) do
    if key not in [nil, ""] and not Team.keeps_photo_copies?(was),
      do: check_team(will_be, now),
      else: :ok
  end

  defp check(team, now) do
    with {:ok, keys} <- list_copies(team),
         members = Member |> where([m], m.team_id == ^team.id) |> Repo.all(),
         d4h = D4H.build_context_from_team(team),
         {:ok, documents} <- list_documents(team, d4h) do
      found =
        members
        |> plan(documents, keys)
        |> Enum.flat_map(&run(&1, d4h, now))

      team |> MemberCard.get_all_current(found) |> RefreshMemberCard.resend_cards(now)
    end
  end

  defp list_copies(team) do
    case FileStore.keys(:teams, team.id, :photo_copy) do
      {:ok, keys} ->
        {:ok, keys}

      {:error, reason} ->
        Logger.warning("photo check for team #{team.id}: copies not listed: #{inspect(reason)}")
        :error
    end
  end

  defp list_documents(team, d4h) do
    {:ok, D4H.fetch_member_photo_documents(d4h)}
  rescue
    error ->
      Logger.warning("photo check for team #{team.id}: list failed: #{Exception.message(error)}")
      :error
  end

  @doc """
  What the team's check does, from its members, the team's records' photo documents, and
  the keys of the copies kept. A list of:

  - `{:fetch, member, updated_at, delete, delete_if_failed}`: a member on the list with
    no photo stored, another time, or no copy at that time. `delete` is their other
    copies; `delete_if_failed` leaves the one their row serves now.
  - `{:clear, member, delete}`: a member off the list who had a photo.
  - `{:delete, member, delete}`: copies of a member at a time that isn't theirs, and
    `{:delete, nil, delete}` for copies of nobody the team has.
  """
  def plan(members, documents, keys) do
    versions = versions(documents)
    copies = Enum.group_by(keys, &copy_member_id/1)
    ids = MapSet.new(members, & &1.id)

    member_actions =
      Enum.flat_map(members, fn member ->
        plan_member(member, versions[member.d4h_member_id], Map.get(copies, member.id, []))
      end)

    strays =
      for {id, keys} <- copies, not MapSet.member?(ids, id), key <- keys, do: key

    if strays == [],
      do: member_actions,
      else: Enum.concat(member_actions, [{:delete, nil, strays}])
  end

  # By the member's D4H id, the latest when there's more than one, to the second as
  # photo_changed_at keeps it.
  defp versions(documents) do
    documents
    |> Enum.filter(&(&1.d4h_target_id != nil and &1.updated_at != nil))
    |> Enum.group_by(& &1.d4h_target_id, &DateTime.truncate(&1.updated_at, :second))
    |> Map.new(fn {id, times} -> {id, Enum.max(times, DateTime)} end)
  end

  defp copy_member_id(key) do
    case Member.photo_copy_of(key) do
      {id, _version} -> id
      nil -> nil
    end
  end

  defp plan_member(%Member{has_photo: true} = member, nil, keys), do: [{:clear, member, keys}]
  defp plan_member(%Member{}, nil, []), do: []
  defp plan_member(%Member{} = member, nil, keys), do: [{:delete, member, keys}]

  defp plan_member(%Member{} = member, updated_at, keys) do
    version = DateTime.to_unix(updated_at)
    {current, old} = Enum.split_with(keys, &(version_of(&1) == version))

    if member.has_photo and same_time?(member.photo_changed_at, updated_at) and current != [] do
      if old == [], do: [], else: [{:delete, member, old}]
    else
      served = Member.photo_version(member)
      [{:fetch, member, updated_at, old, Enum.reject(old, &(version_of(&1) == served))}]
    end
  end

  defp version_of(key), do: key |> Member.photo_copy_of() |> elem(1)

  defp same_time?(nil, _updated_at), do: false
  defp same_time?(_changed_at, nil), do: false
  defp same_time?(changed_at, updated_at), do: DateTime.compare(changed_at, updated_at) == :eq

  # Each returns the ids of members with a photo where there was none.
  defp run({:delete, nil, keys}, _d4h, _now) do
    FileStore.delete_later(keys)
    []
  end

  defp run({:delete, member, keys}, _d4h, _now) do
    if_unchanged(member, fn _row -> FileStore.delete_later(keys) end)
    []
  end

  defp run({:clear, member, keys}, _d4h, now) do
    if_unchanged(member, fn _row ->
      store(member, false, now)
      FileStore.delete_later(keys)
    end)

    []
  end

  defp run({:fetch, member, updated_at, delete, delete_if_failed}, d4h, now) do
    case if_unchanged(member, &fetch(&1, d4h, updated_at, delete, delete_if_failed, now)) do
      :found -> [member.id]
      _other -> []
    end
  end

  # Under the member's lock, with their row read again: nothing when it moved since the
  # check read it.
  defp if_unchanged(member, fun) do
    lock(member, fn -> Member |> Repo.get(member.id) |> unchanged(member, fun) end)
  end

  defp unchanged(nil, _member, _fun), do: :gone

  defp unchanged(row, member, fun),
    do: if(moved?(row, member), do: :moved, else: fun.(row))

  defp fetch(row, d4h, updated_at, delete, delete_if_failed, now) do
    version = DateTime.to_unix(updated_at)

    with {:ok, bytes, _filename} <- D4H.fetch_member_image(d4h, row.d4h_member_id),
         :ok <- LoadImage.put_photo_copy(row, version, bytes) do
      row
      |> Ecto.Changeset.change(has_photo: true, photo_changed_at: updated_at)
      |> Repo.update!()

      FileStore.delete_later(delete)
      if row.has_photo, do: :changed, else: found(row, now)
    else
      failed -> fetch_failed(row, delete_if_failed, failed)
    end
  rescue
    error in Req.TransportError -> fetch_failed(row, delete_if_failed, error)
  end

  defp found(row, now) do
    PhotoAsk.close_for_member(row, now)
    :found
  end

  defp fetch_failed(row, delete_if_failed, reason) do
    Logger.warning("photo check: member #{row.id}'s photo not copied: #{failure(reason)}")
    FileStore.delete_later(delete_if_failed)
    :failed
  end

  defp failure({:error, %{status: status}}), do: "HTTP #{status}"
  defp failure(%Req.TransportError{} = error), do: Exception.message(error)
  defp failure(other), do: inspect(other)

  defp moved?(row, member),
    do:
      row.has_photo != member.has_photo or
        not same_time_or_nil?(row.photo_changed_at, member.photo_changed_at)

  defp same_time_or_nil?(nil, nil), do: true
  defp same_time_or_nil?(a, b), do: same_time?(a, b)

  defp photo_fields(member, row),
    do: %{member | has_photo: row.has_photo, photo_changed_at: row.photo_changed_at}

  @doc """
  Runs `fun` under the member's photo lock (#110), for anything that writes their
  `has_photo`, `photo_changed_at`, or copies.
  """
  def lock(%Member{id: id}, fun), do: Lock.run("member-photo:#{id}", fun)

  @doc """
  Stores `has_photo` without a check. With `now`, for a photo SAR Duty set or removed,
  or one the check found removed, it stores `photo_changed_at` too, which the photo's URL
  carries (#1028).
  """
  # By id, so a struct read before the last check still writes.
  def store(member, has_photo, now \\ nil)

  def store(%Member{id: id} = member, has_photo, nil) when is_boolean(has_photo) do
    Member |> where([m], m.id == ^id) |> Repo.update_all(set: [has_photo: has_photo])
    %{member | has_photo: has_photo}
  end

  def store(%Member{id: id} = member, has_photo, %DateTime{} = now) when is_boolean(has_photo) do
    changed_at = DateTime.truncate(now, :second)

    Member
    |> where([m], m.id == ^id)
    |> Repo.update_all(set: [has_photo: has_photo, photo_changed_at: changed_at])

    %{member | has_photo: has_photo, photo_changed_at: changed_at}
  end
end
