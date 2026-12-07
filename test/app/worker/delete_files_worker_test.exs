defmodule App.Worker.DeleteFilesWorkerTest do
  # Not async: it changes the store, which is the app's config.
  use App.DataCase
  use Oban.Testing, repo: App.Repo, engine: Oban.Engines.Lite

  alias App.Adapter.FileStore
  alias App.Worker.DeleteFilesWorker

  @keys ["orgs/4/logo/logo.png", "orgs/5/logo/logo.png"]

  test "fails while the store refuses a delete, so Oban retries, and finishes once all are gone" do
    App.FileStoreOff.use_s3()
    {:ok, refused} = Agent.start_link(fn -> MapSet.new(["/orgs/5/logo/logo.png"]) end)
    {:ok, deleted} = Agent.start_link(fn -> [] end)

    Req.Test.stub(FileStore, fn conn ->
      if Agent.get(refused, &MapSet.member?(&1, conn.request_path)) do
        Plug.Conn.send_resp(conn, 403, "<Error><Code>AccessDenied</Code></Error>")
      else
        Agent.update(deleted, &[conn.request_path | &1])
        Plug.Conn.send_resp(conn, 204, "")
      end
    end)

    assert {:error, "1 of 2 files not deleted"} =
             perform_job(DeleteFilesWorker, %{keys: @keys})

    assert Agent.get(deleted, & &1) == ["/orgs/4/logo/logo.png"]

    Agent.update(refused, fn _ -> MapSet.new() end)
    assert :ok = perform_job(DeleteFilesWorker, %{keys: @keys})
    assert "/orgs/5/logo/logo.png" in Agent.get(deleted, & &1)
  end

  test "a server with its store off keeps the job for a retry, 10 tries in all" do
    App.FileStoreOff.turn_off()

    assert {:error, "2 of 2 files not deleted"} =
             perform_job(DeleteFilesWorker, %{keys: @keys})

    assert %{changes: %{max_attempts: 10}} = DeleteFilesWorker.new(%{keys: @keys})
  end

  test "delete_later/1 queues one job with the keys, and none for no keys" do
    Oban.Testing.with_testing_mode(:manual, fn ->
      assert FileStore.delete_later([]) == :ok
      refute_enqueued(worker: DeleteFilesWorker)

      assert FileStore.delete_later(@keys) == :ok
      assert_enqueued(worker: DeleteFilesWorker, args: %{keys: @keys})
    end)
  end
end
