defmodule App.Operation.AddOwnPhoto do
  @moduledoc """
  A member adds their own photo (#1029). It waits for a team admin, who accepts it
  (App.Operation.AcceptMemberPhoto) or declines it (App.Operation.DeclineMemberPhoto):
  a member never changes their own photo without one. Nothing here reaches the team's
  records, and the member's ID card keeps the photo it has.

  SAR Duty keeps the photo as taken, the copy Service.MemberPhoto.prepare/1 made, in the
  file store (docs/files.md), and where the member placed it on the row, so a team admin
  can place it again. With Clean up (#1031) it keeps the cleaned-up photo too, and
  whether the member left the switch on. A member has one waiting photo: a new one
  replaces it. Adding one closes a team admin's ask for it (App.Operation.AskForPhoto).
  """

  import Ecto.Query

  alias App.Adapter.FileStore
  alias App.Model.Member
  alias App.Model.MemberPhoto
  alias App.Model.PhotoAsk
  alias App.Model.Team
  alias App.Repo

  require Logger

  @doc """
  `photo` is `%{bytes:, width:, height:}` from Service.MemberPhoto.prepare/1, and
  `placed` where the member put it, as Service.MemberPhoto.placement/1 reads the form.
  With Clean up (#1031), `clean_up` is `{cleaned, on?}`: the cleaned-up photo, as
  App.Operation.CleanUpPhoto gives it, and whether the Clean up switch was on, so
  whether `placed` is on the cleaned-up photo. Both photos are kept. It is nil with
  Clean up off, or when it did not answer. `{:ok, member_photo}`, or `{:error, :not_kept}`
  when the store refused a file.

  `ask` is the ask whose link they came from, or nil for a member logged in. The link
  adds one photo: `{:error, :ended}` when the ask closed first, and nothing is kept.
  """
  def call(member, photo, placed, clean_up \\ nil, ask \\ nil)

  def call(%Member{} = member, %{bytes: bytes} = photo, placed, clean_up, ask)
      when is_binary(bytes) do
    {cleaned, on?} = clean_up || {%{bytes: nil, width: nil, height: nil}, false}
    row = row(member, photo, placed, cleaned, on?)

    result =
      MemberPhoto.locked(member.id, fn ->
        with {:ok, keys} <- put_files(row, bytes, cleaned.bytes) do
          add(member, row, keys, ask)
        end
      end)

    Team.to_do_changed(result, member.team_id)
  end

  defp row(member, photo, placed, cleaned, on?) do
    {turns, square} = Service.MemberPhoto.normalize(placed)

    %MemberPhoto{
      team_id: member.team_id,
      member_id: member.id,
      files_token: FileStore.new_token(),
      width: photo.width,
      height: photo.height,
      turns: turns,
      x: square.x,
      y: square.y,
      side: square.side,
      clean_up: on?,
      cleaned_width: cleaned.width,
      cleaned_height: cleaned.height
    }
  end

  # The files first, then the row: a store that refuses one leaves the member as they
  # were (docs/files.md).
  defp put_files(row, bytes, cleaned_bytes) do
    files = [{:taken, bytes}] ++ if(cleaned_bytes, do: [{:cleaned, cleaned_bytes}], else: [])

    Enum.reduce_while(files, {:ok, []}, fn {shape, bytes}, {:ok, keys} ->
      key = MemberPhoto.file_key(row, shape)

      case FileStore.put(key, bytes, "image/jpeg") do
        :ok ->
          {:cont, {:ok, [key | keys]}}

        {:error, reason} ->
          Logger.warning("Member photo not stored: #{inspect(reason)}")
          FileStore.delete_later(keys)
          {:halt, {:error, :not_kept}}
      end
    end)
  end

  defp add(member, row, keys, ask) do
    with {:error, reason} <- Repo.transaction(fn -> insert(member, row, ask) end) do
      FileStore.delete_later(keys)
      {:error, reason}
    end
  end

  defp insert(member, row, ask) do
    now = DateTime.utc_now()
    # Read under the member's lock, so two saves from one link never both pass.
    if ask && !PhotoAsk.close(ask, now), do: Repo.rollback(:ended)
    member |> delete_waiting() |> Enum.each(&delete_files/1)
    photo = Repo.insert!(row)
    # They answered a team admin's ask (#1030), so its link stops working.
    PhotoAsk.close_for_member(member, now)
    photo
  end

  defp delete_waiting(member) do
    waiting =
      MemberPhoto
      |> where([p], p.team_id == ^member.team_id and p.member_id == ^member.id)
      |> where([p], p.status == :waiting)

    replaced = Repo.all(waiting)
    Repo.delete_all(waiting)
    replaced
  end

  @doc """
  One of a waiting photo's files, `:taken` or `:cleaned`, or nil: once it is gone, or
  for a photo with no cleaned-up copy.
  """
  def bytes(%MemberPhoto{} = photo, shape \\ :taken) when shape in [:taken, :cleaned] do
    with true <- shape == :taken or MemberPhoto.cleaned?(photo),
         {:ok, bytes} <- photo |> MemberPhoto.file_key(shape) |> FileStore.get() do
      bytes
    else
      _none -> nil
    end
  end

  @doc "Queues the photo's files' delete, in the transaction that decides or replaces it. `:ok`."
  def delete_files(%MemberPhoto{} = photo) do
    [:taken, :cleaned] |> Enum.map(&MemberPhoto.file_key(photo, &1)) |> FileStore.delete_later()
  end
end
