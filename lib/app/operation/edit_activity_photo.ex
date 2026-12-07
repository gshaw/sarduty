defmodule App.Operation.EditActivityPhoto do
  @moduledoc """
  A team admin edits an accepted activity photo (#1032, part 8): quarter turns, an angle
  to straighten it, and Clean up. The settings go on the row, and the copies to show and
  for tiles are made again from the original with them
  (Service.ActivityPhoto.plan/2 and edit/3). The original is never changed, so Download
  original still gives the photo as it came, and `revert/3` brings the copies back.

  Every file of an edit, the original too, goes under a new `file_token`, and the row
  moves to it only once all three are there; then the old token's files go. A file that
  does not save leaves the row on its old token, so nothing anyone sees changes. What
  did save, or an old file that does not delete, is only left over: deleting the team
  takes its whole prefix.

  One edit, or none: saving replaces the last, and there is no history. Clean up runs
  inline, as the team admin waits for it (docs/jobs.md), through App.Adapter.CleanUp.
  When it does not answer, the photo saves without it.
  """

  alias App.Accounts.User
  alias App.Adapter.CleanUp
  alias App.Adapter.FileStore
  alias App.Model.ActivityPhoto
  alias App.Model.Team
  alias App.Repo

  require Logger

  # The cleaned-up photo Edit photo shows while the team admin decides: big enough to
  # judge the light by, small enough to send to the page.
  @preview_side 1200

  @doc "Whether Clean up runs at all. With it off, Edit photo has no switch."
  def clean_up_available?, do: CleanUp.available?()

  @doc "Pure. Whether the photo can be edited: `:ok`, or `{:error, :waiting}` before a team admin accepts it."
  def check(%ActivityPhoto{status: :accepted}), do: :ok
  def check(%ActivityPhoto{}), do: {:error, :waiting}

  @doc """
  Saves `settings`, `%{turns:, angle:, clean_up:}`, on the team's photo, and makes its
  copies again from the original. Settings with nothing to do clear the edit.
  `{:ok, photo}`, whose `clean_up` is false when Clean up did not answer; or
  `{:error, reason}` with nothing changed: `:waiting`, `:gone` for a photo deleted
  since, or `:files` when the original cannot be read or the copies did not save.
  """
  def call(%Team{} = team, %ActivityPhoto{} = photo, settings, user, %DateTime{} = now)
      when is_struct(user, User) or is_nil(user) do
    settings = settings(settings)

    # The row as it is now, through its team: the page may hold an older one.
    with %ActivityPhoto{} = photo <- Repo.get_by(ActivityPhoto, id: photo.id, team_id: team.id),
         :ok <- check(photo),
         {:ok, files} <- files(photo, settings),
         {:ok, token} <- put(photo, files) do
      save(photo, token, %{settings | clean_up: files.cleaned?}, user, now)
    else
      nil -> {:error, :gone}
      {:error, _reason} = error -> error
    end
  end

  defp settings(settings) do
    settings = Service.ActivityPhoto.settings(settings)
    %{settings | clean_up: settings.clean_up and clean_up_available?()}
  end

  defp save(photo, token, settings, user, now) do
    edited? = Service.ActivityPhoto.plan(settings, {photo.width, photo.height}) != []

    fields =
      settings
      |> Map.take([:turns, :angle, :clean_up])
      |> Map.merge(%{
        file_token: token,
        edited_by_user_id: if(edited?, do: user && user.id),
        edited_at: if(edited?, do: now)
      })

    # Forced, each one: a field the same as the row read may be another save's since,
    # and the row must hold this save's settings with this save's files.
    changeset =
      Enum.reduce(fields, Ecto.Changeset.change(photo), fn {field, value}, changeset ->
        Ecto.Changeset.force_change(changeset, field, value)
      end)

    with {:ok, saved} <- Repo.update(changeset) do
      delete_old(photo)
      {:ok, saved}
    end
  end

  @doc "Revert to original: clears the edit and makes the copies again as they came."
  def revert(%Team{} = team, %ActivityPhoto{} = photo, %DateTime{} = now),
    do: call(team, photo, %{turns: 0, angle: 0, clean_up: false}, nil, now)

  defp files(photo, settings) do
    steps = Service.ActivityPhoto.plan(settings, {photo.width, photo.height})

    with {:ok, original} <- original(photo),
         {:ok, files} <- Service.ActivityPhoto.edit(original, steps, &clean_up/1) do
      {:ok, Map.put(files, :original, original)}
    else
      error ->
        Logger.error("An activity photo did not edit: #{inspect(error)}")
        {:error, :files}
    end
  end

  defp clean_up(jpeg) do
    case CleanUp.call(jpeg, :activity) do
      {:ok, %{bytes: bytes}} -> {:ok, bytes}
      error -> error
    end
  end

  defp put(photo, files) do
    token = FileStore.new_token()

    case put_each(%{photo | file_token: token}, files) do
      :ok ->
        {:ok, token}

      error ->
        Logger.error("An activity photo's copies did not save: #{inspect(error)}")
        {:error, :files}
    end
  end

  defp put_each(photo, files) do
    photo
    |> ActivityPhoto.keys()
    |> Enum.reduce_while(:ok, fn {size, key}, :ok ->
      case FileStore.put(key, files[size], "image/jpeg") do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp delete_old(photo) do
    for {_size, key} <- ActivityPhoto.keys(photo), do: FileStore.delete(key)
    :ok
  end

  defp original(photo), do: photo |> ActivityPhoto.key(:original) |> FileStore.get()

  @doc """
  The photo as Clean up returns it, for Edit photo to show beside the switch: the
  original, at up to 1200 px, before any turn. `{:ok, jpeg}`, or `{:error, reason}`
  when Clean up is off or did not answer.
  """
  def preview(%ActivityPhoto{} = photo) do
    with {:ok, original} <- original(photo),
         {:ok, jpeg} <- Service.Image.jpeg(original, @preview_side),
         {:ok, %{bytes: bytes}} <- CleanUp.call(jpeg, :activity) do
      {:ok, bytes}
    end
  end
end
