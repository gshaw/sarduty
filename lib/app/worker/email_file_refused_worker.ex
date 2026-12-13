defmodule App.Worker.EmailFileRefusedWorker do
  @moduledoc """
  Emails whoever added a file that the virus check refused (#1184 R35, R36). The file's
  row is gone by the time it runs, so the job carries its name and the ids of its
  record and its adder's login.
  """

  use Oban.Worker, queue: :default, max_attempts: 5

  alias App.Accounts.User
  alias App.Mailer.FileRefusedMailer
  alias App.Model.Activity
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Repo

  @doc "Queues the email for `file`, refused for `reason`: `:virus` or `:unreadable`."
  def enqueue(%RecordFile{} = file, reason) when reason in [:virus, :unreadable] do
    %{
      team_id: file.team_id,
      user_id: file.added_by_user_id,
      name: file.name,
      activity_id: file.activity_id,
      equipment_item_id: file.equipment_item_id,
      equipment_model_id: file.equipment_model_id,
      reason: reason
    }
    |> new()
    |> Oban.insert!()

    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    team = Repo.get(Team, args["team_id"])
    user = Repo.get(User, args["user_id"])
    on = team && on_text(team, args)

    if team && user && on do
      reason = if args["reason"] == "virus", do: :virus, else: :unreadable

      case FileRefusedMailer.deliver(user, team, %{name: args["name"], on: on, reason: reason}) do
        {:ok, _email} -> :ok
        {:error, reason} -> {:error, reason}
      end
    else
      {:cancel, "the team, the login, or the record is gone"}
    end
  end

  # The record as a file's On names it (#1184 R16, R40).
  defp on_text(team, %{"activity_id" => id}) when is_integer(id) do
    with %Activity{} = a <- Repo.get_by(Activity, id: id, team_id: team.id),
         do: "#{a.ref_id}: #{a.title}"
  end

  defp on_text(team, %{"equipment_item_id" => id}) when is_integer(id) do
    with %EquipmentItem{} = item <- Repo.get_by(EquipmentItem, id: id, team_id: team.id),
         do: item.title
  end

  defp on_text(team, %{"equipment_model_id" => id}) when is_integer(id) do
    with %EquipmentModel{} = model <- Repo.get_by(EquipmentModel, id: id, team_id: team.id),
         do: "Every #{model.title}"
  end

  defp on_text(_team, _args), do: nil
end
