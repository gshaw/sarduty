defmodule App.Operation.RunEquipmentBatch do
  @moduledoc """
  The one thing at a time that writes a batch (#1224) to D4H: a send
  (SendEquipmentBatch) or a photo sent again (RetryBatchPhoto). `start/3` runs it under
  App.TaskSupervisor, not the page that asked, so closing the page stops nothing, and
  under a lock only one process on either server can hold (App.Lock.try_run/2), so it
  never runs twice at once. A server that dies lets go of it. Its name on this server is
  for the pages here to watch.

  Every step is saved as `:sending` before its write. `settle/1` is for what a process
  that died left behind: a step whose change set row says it was applied is added, with
  the id on the row, and any other is unknown, since D4H may have it. Nothing is sent
  again by itself.
  """

  import Ecto.Query

  alias App.Adapter.FileStore
  alias App.Lock
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPhoto
  alias App.Model.EquipmentBatchSetup
  alias App.Repo

  @doc """
  Runs `claim`, then `work` on what it claimed. Answers once the claim is settled, as
  `{:ok, claimed}` or its `{:error, reason}`: `:sending` when something is running.
  """
  def start(%EquipmentBatch{} = batch, claim, work) do
    caller = self()
    answer = make_ref()

    {:ok, pid} =
      Task.Supervisor.start_child(App.TaskSupervisor, fn ->
        run(batch, claim, work, &send(caller, {answer, &1}))
      end)

    monitor = Process.monitor(pid)

    receive do
      {^answer, result} ->
        Process.demonitor(monitor, [:flush])
        result

      {:DOWN, ^monitor, :process, ^pid, _reason} ->
        {:error, "SAR Duty could not start the send. Try again."}
    end
  end

  defp run(batch, claim, work, answer) do
    case batch |> key() |> Lock.try_run(fn -> named(batch, claim, work, answer) end) do
      {:ok, _done} -> after_run(batch)
      :busy -> answer.({:error, :sending})
    end
  catch
    kind, reason ->
      after_run(batch)
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp named(batch, claim, work, answer) do
    :yes = batch |> name() |> :global.register_name(self())
    result = claim.()
    answer.(result)
    with {:ok, claimed} <- result, do: work.(claimed)
  after
    batch |> name() |> :global.unregister_name()
  end

  # The lock goes before the pages are told, so what they do next isn't refused.
  defp after_run(batch) do
    settle(batch)
    EquipmentBatch.changed(batch)
  end

  # The time keeps 2 databases with the same ids, as tests have, apart.
  defp name(batch), do: {__MODULE__, batch.id, batch.inserted_at}

  defp key(batch),
    do: "equipment_batch_run:#{batch.id}:#{DateTime.to_unix(batch.inserted_at, :microsecond)}"

  @doc "Whether something is writing the batch to D4H now, on either server."
  def running?(%EquipmentBatch{} = batch), do: batch |> key() |> Lock.held?()

  @doc """
  The process writing the batch on this server now, or nil. Watch it, then settle/1 once
  it's down.
  """
  def pid(%EquipmentBatch{} = batch) do
    case batch |> name() |> :global.whereis_name() do
      :undefined -> nil
      pid -> pid
    end
  end

  @steps [EquipmentBatchSetup, EquipmentBatchItem, EquipmentBatchPhoto]
  @tried EquipmentBatch.outcomes() -- [:unsent]
  @left EquipmentBatch.outcomes() -- [:added]

  @doc """
  The batch as it is now, with nothing left `:sending` by a process that's gone. A send
  that died before its first write puts the batch back as it was.
  """
  def settle(%EquipmentBatch{} = batch) do
    if stopped?(batch), do: settle_stopped(batch)
    Repo.get!(EquipmentBatch, batch.id)
  end

  # What's saved is read before the lock is looked for: a send that has finished since
  # saved its answers first.
  defp stopped?(batch), do: sending?(batch) and not running?(batch)

  defp sending?(batch) do
    status = EquipmentBatch |> where(id: ^batch.id) |> select([b], b.status) |> Repo.one!()
    status == :sending or Enum.any?(@steps, &exists?(&1, batch, [:sending]))
  end

  defp steps(schema, batch, outcomes) do
    where(schema, [s], s.equipment_batch_id == ^batch.id and s.outcome in ^outcomes)
  end

  defp settle_stopped(batch) do
    Repo.transaction(fn ->
      EquipmentBatch.hold!(batch.id)

      if stopped?(batch) do
        @steps |> Enum.flat_map(&asked(&1, batch)) |> Enum.each(&settle_step/1)
        finish!(batch, "The send stopped early. Review the batch and send what's left.")
      end
    end)
  end

  defp asked(schema, batch),
    do: schema |> steps(batch, [:sending]) |> preload(:change_set_row) |> Repo.all()

  @stopped "The send stopped before this was answered."

  defp settle_step(%{change_set_row: %ChangeSetRow{status: :applied} = row} = step),
    do: record!(step, {:added, row.d4h_record_id, row.new_value["d4h_document_id"]})

  defp settle_step(step), do: record!(step, {:unknown, @stopped})

  @doc """
  Saves how a step went: `{:added, d4h_id, d4h_document_id}`, or `{outcome, text}`. A
  photo D4H has is deleted from the file store, and an item's barcode is the team copy's
  to hold now.
  """
  def record!(step, {:added, d4h_id, document_id}) do
    fields =
      case step do
        %EquipmentBatchItem{} -> [d4h_id: d4h_id, code_key: nil]
        %EquipmentBatchSetup{} -> [d4h_id: d4h_id]
        %EquipmentBatchPhoto{} -> [d4h_document_id: document_id]
      end

    {:ok, step} =
      Repo.transaction(fn ->
        delete_files(step)

        step
        |> Ecto.Changeset.change([outcome: :added, failure: nil] ++ fields)
        |> Repo.update!()
      end)

    step
  end

  def record!(step, {outcome, text}) when outcome in [:refused, :unknown],
    do: step |> Ecto.Changeset.change(outcome: outcome, failure: text) |> Repo.update!()

  defp delete_files(%EquipmentBatchPhoto{} = photo),
    do: photo |> EquipmentBatchPhoto.keys() |> FileStore.delete_later()

  defp delete_files(_step), do: :ok

  @doc """
  The batch's status once nothing is writing it: sent when D4H has every item and photo,
  needs attention when it has some or may have, and a draft again when nothing was asked
  of it. `text` says why a send stopped before it started.
  """
  def finish!(batch, text \\ nil) do
    batch = Repo.get!(EquipmentBatch, batch.id)
    changes = [status: status(batch), version: batch.version + 1, send_error: text]
    batch |> Ecto.Changeset.change(changes) |> Repo.update!()
  end

  @doc "The status finish!/2 gives the batch."
  def status(batch) do
    cond do
      not Enum.any?(@steps, &exists?(&1, batch, @tried)) -> :draft
      not exists?(EquipmentBatchItem, batch, [:added]) or left?(batch) -> :needs_attention
      true -> :sent
    end
  end

  defp exists?(schema, batch, outcomes), do: schema |> steps(batch, outcomes) |> Repo.exists?()

  defp left?(batch) do
    photos = steps(EquipmentBatchPhoto, batch, @left)

    exists?(EquipmentBatchItem, batch, @left) or
      photos |> where([p], p.state != :refused) |> Repo.exists?()
  end
end
