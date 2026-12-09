defmodule App.Adapter.FileStorePayloadTest do
  @moduledoc """
  Files go in the file store, never SQLite (docs/files.md): Litestream copies the
  database whole, so a file's bytes in a row slow every backup and every restore. A
  `:binary` schema field fails here unless it is listed below with what it holds: a
  credential, which is no file, or a payload from before the store that waits for its
  move.
  """
  use ExUnit.Case, async: true

  @credentials %{
    {App.Accounts.UserPasskey, :credential_id} => "a passkey's id, as the browser gave it",
    {App.Accounts.UserPasskey, :public_key} => "a passkey's public key",
    {App.Accounts.UserToken, :token} => "a session's or a login code's token"
  }

  # In SQLite since before the store (#1067). Each goes when its kind moves there
  # (docs/files.md, Coming). Never add one: a new file is a FileStore kind.
  @awaiting_move %{
    {App.Model.CertificateFile, :bytes} => "certificates",
    {App.Model.FormPage, :bytes} => "forms",
    {App.Model.PublishedPDFFile, :bytes} => "letters",
    {App.Model.OutboxAttachment, :data} => "what an Outbox email carried (docs/outbox.md)"
  }

  test "no schema keeps a file's bytes in SQLite" do
    listed = Map.merge(@credentials, @awaiting_move)
    found = binary_fields()

    new = Enum.reject(found, &Map.has_key?(listed, &1))

    assert new == [],
           "Put these files in App.Adapter.FileStore (docs/files.md), never a :binary " <>
             "column. A credential goes in @credentials with what it holds: #{inspect(new)}"

    gone = Map.keys(listed) -- found
    assert gone == [], "No longer :binary fields, so take them off the lists: #{inspect(gone)}"
  end

  defp binary_fields do
    {:ok, modules} = :application.get_key(:sarduty, :modules)

    for module <- modules,
        Code.ensure_loaded?(module),
        function_exported?(module, :__schema__, 1),
        module.__schema__(:source),
        field <- module.__schema__(:fields),
        module.__schema__(:type, field) == :binary,
        do: {module, field}
  end
end
