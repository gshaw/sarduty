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
end
