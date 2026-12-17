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

  defp rows(sql), do: Repo.query!(sql).rows
end
