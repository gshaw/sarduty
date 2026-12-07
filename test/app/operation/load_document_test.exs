defmodule App.Operation.LoadDocumentTest do
  use ExUnit.Case, async: true

  alias App.Operation.LoadDocument

  test "names the file after its title, with the type's extension" do
    assert LoadDocument.filename("Standard First Aid", "application/pdf", "Certificate") ==
             "Standard First Aid.pdf"

    assert LoadDocument.filename("ICS-100 / 200", "image/png", "Certificate") ==
             "ICS-100 200.png"

    assert LoadDocument.filename("/?!", "application/x-unknown", "Certificate") ==
             "Certificate"
  end
end
