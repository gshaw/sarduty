defmodule App.SchemaTest do
  use App.DataCase

  test "every foreign key can wait for the commit, which a restored team and the SQLite copy need" do
    assert rows("""
           SELECT conname::text FROM pg_constraint
           WHERE contype = 'f' AND NOT (condeferrable AND NOT condeferred)
           """) == []
  end

  test "no text column has a length limit, which SQLite never had: use :text" do
    assert rows("""
           SELECT table_name::text, column_name::text FROM information_schema.columns
           WHERE table_schema = 'public' AND data_type = 'character varying'
           """) == []
  end

  test "text sorts by byte and lower() knows accents, the same on every machine" do
    assert rows("SELECT lower('ÉCOLE'), 'Z' < 'a'") == [["école", true]]
  end

  # `in` is for a Postgres array, and a list field is JSON: it compiles, and fails when run.
  test "no query asks whether a value is in a list field: use jsonb_exists" do
    {:ok, modules} = :application.get_key(:sarduty, :modules)

    lists =
      for module <- modules,
          Code.ensure_loaded?(module) and function_exported?(module, :__schema__, 1),
          field <- module.__schema__(:fields),
          match?({:array, _type}, module.__schema__(:type, field)),
          uniq: true,
          do: field

    assert :tags in lists
    bare = ~r/\^[\w.]+ (not )?in \w+\.(#{Enum.join(lists, "|")})\b/

    assert for(file <- Path.wildcard("lib/**/*.ex"), File.read!(file) =~ bare, do: file) == []
  end

  defp rows(sql), do: Repo.query!(sql).rows
end
