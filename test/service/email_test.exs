defmodule Service.EmailTest do
  use ExUnit.Case, async: true

  alias Service.Email

  test "trims and lowercases, so two spellings of one address match" do
    assert Email.normalize(" Owner@Example.com\n") == "owner@example.com"
    assert Email.normalize("owner@example.com") == "owner@example.com"
  end

  test "nil and blank are both empty" do
    assert Email.normalize(nil) == ""
    assert Email.normalize("  ") == ""
  end

  # Service.Email is the one home for comparing emails (#1170). A copy that lowercases
  # without trimming, or in SQL, gives a second answer.
  # Lines that lowercase something beside an email, and why.
  @not_emails %{
    "|> Enum.sort_by(&{String.downcase(&1.name), &1.email})" => "sorts by name"
  }

  test "only Service.Email lowercases an email" do
    hits =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          path != "lib/service/email.ex",
          {line, number} <- path |> File.read!() |> String.split("\n") |> Enum.with_index(1),
          Regex.match?(~r/email/i, line),
          Regex.match?(~r/String\.downcase|fragment\(\s*"lower\(/, line),
          not Map.has_key?(@not_emails, String.trim(line)),
          do: "#{path}:#{number}: #{String.trim(line)}"

    assert hits == [], "Use Service.Email instead:\n" <> Enum.join(hits, "\n")
  end
end
