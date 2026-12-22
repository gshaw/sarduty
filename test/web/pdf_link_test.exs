defmodule Web.PDFLinkTest do
  use ExUnit.Case, async: true

  @pdf_link ~r{/pdfs/|(?<!application)/pdf"|/membership-letter|/typst-letter|FormOwner\.(try|page)_path}

  @saves_or_new_tab ~r/\s(target=|kind=\{:external\}|(download|external)[\s=>])/

  test "Web.PDFResponse sends every PDF" do
    found =
      for path <- Path.wildcard("lib/web/controllers/**/*_controller.ex"),
          source = File.read!(path),
          source =~ ~s("application/pdf") or source =~ "attachment.content_type",
          path != "lib/web/controllers/outbox_attachment_controller.ex",
          do: path

    assert found == [], "Send these PDFs with Web.PDFResponse.send_pdf/3: #{inspect(found)}"
  end

  test "a link to one opens in the same tab" do
    links =
      for path <- Path.wildcard("lib/web/**/*.{ex,heex}"),
          [tag] <- Regex.scan(~r/<(?:\.a|\.button|:action|a)\s[^>]*>/s, File.read!(path)),
          tag =~ @pdf_link,
          do: {path, tag}

    assert length(links) > 8

    found =
      for {path, tag} <- links, tag =~ @saves_or_new_tab, do: path

    assert found == [],
           "Drop target, download, and external (/styles/downloads) from: #{inspect(found)}"
  end
end
