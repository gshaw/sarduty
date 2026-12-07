defmodule Web.ErrorHTMLTest do
  use Web.ConnCase, async: true

  import Phoenix.Template

  test "every error page has its code and description as its title" do
    for {code, description} <- [
          {"404", "Not found"},
          {"429", "Too many requests"},
          {"500", "Internal server error"}
        ] do
      html = render_to_string(Web.ErrorHTML, code, "html", [])
      assert html =~ ~r/<title[^>]*>\s*#{code} #{description}\s*· SAR Duty\s*<\/title>/
    end
  end
end
