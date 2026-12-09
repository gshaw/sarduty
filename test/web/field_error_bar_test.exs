defmodule Web.FieldErrorBarTest do
  use ExUnit.Case, async: true

  # A field with an error has the error's bar (/styles/forms): `<.error>` is only the
  # words, and the field's wrapper adds `field-error`. A template that draws an error
  # and never names the bar forgot it, as Add photos and the check box did (#1041).

  # Templates whose errors sit where a bar cannot, each with why.
  @no_bar %{
    {"lib/web/live/activity_org_form_live.ex", "row_answer"} =>
      "an answer in a table cell, which marks its input or select is-invalid"
  }

  # Each function's template that draws an error: {path, function}, and whether it
  # names the bar.
  defp errors_drawn do
    for path <- Path.wildcard("lib/web/**/*.ex"),
        [function, name] <-
          Regex.scan(~r/^  defp? (\w+)\(.*?(?=^  defp? |\z)/ms, File.read!(path)),
        [template] <- Regex.scan(~r/~H"""(.*?)"""/s, function, capture: :all_but_first),
        template =~ ~r/<\.error[\s>]/,
        do: {{path, name}, template =~ "field-error"}
  end

  test "every template that draws a field's error names the error's bar" do
    missing =
      for {key, false} <- errors_drawn(), not Map.has_key?(@no_bar, key), do: key

    assert missing == [],
           "Add field-error to the field's wrapper when it has errors, in: #{inspect(missing)}"
  end

  test "every exception still draws an error without the bar" do
    without = for {key, false} <- errors_drawn(), do: key

    for {key, _why} <- @no_bar,
        do: assert(key in without, "#{inspect(key)} needs no exception now")
  end
end
