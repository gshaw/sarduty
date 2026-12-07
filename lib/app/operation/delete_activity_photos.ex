defmodule App.Operation.DeleteActivityPhotos do
  @moduledoc """
  A team admin deletes photos that wait on an activity (#1032): each row and its three
  files, for good, through App.Operation.DeleteActivityPhoto. One whose files did not
  delete stays, to delete again.
  """

  alias App.Model.Activity
  alias App.Model.ActivityPhoto
  alias App.Model.Team
  alias App.Operation.DeleteActivityPhoto
  alias App.Repo
  alias Service.Format

  @doc """
  Deletes the activity's waiting photos among `ids`, which come from the browser: only
  the team's, on this activity, and still waiting (ActivityPhoto.waiting_among/3).
  `{:ok, %{deleted:, kept:}}`, counts: `kept` are the ones the file store refused.
  """
  def call(%Team{} = team, %Activity{} = activity, ids) when is_list(ids) do
    results =
      team
      |> ActivityPhoto.waiting_among(activity, ids)
      |> Repo.all()
      |> Enum.map(&DeleteActivityPhoto.call(team, &1, %{team_admin?: true}))

    deleted = Enum.count(results, &(&1 == :ok))
    {:ok, %{deleted: deleted, kept: length(results) - deleted}}
  end

  @doc ~s(What the page says after `call/3`, as `{kind, text}`: "3 photos deleted.")
  def result_text(%{deleted: deleted, kept: 0}),
    do: {:info, Format.count(deleted, one: "%d photo deleted.", many: "%d photos deleted.")}

  # The file store refused some: they stay waiting, to delete again.
  def result_text(%{deleted: deleted, kept: kept}) do
    stayed =
      Format.count(kept,
        one: "%d photo did not delete. Delete it again.",
        many: "%d photos did not delete. Delete them again."
      )

    went = Format.count(deleted, one: "%d photo deleted.", many: "%d photos deleted.")
    {:error, if(deleted > 0, do: "#{went} #{stayed}", else: stayed)}
  end
end
