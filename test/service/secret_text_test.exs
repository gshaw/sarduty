defmodule Service.SecretTextTest do
  use ExUnit.Case, async: true

  alias Service.SecretText

  @pem "-----BEGIN CERTIFICATE-----\nbWFkZSB1cA==\n-----END CERTIFICATE-----\n"
  @json Jason.encode!(%{client_email: "a@example.com", private_key: @pem})

  test "base64 gives back the text, line breaks and all" do
    assert @pem |> Base.encode64() |> SecretText.read("KEY") == @pem
    assert @json |> Base.encode64() |> SecretText.read("KEY") == @json

    assert [{:Certificate, "made up", _}] =
             @pem |> Base.encode64() |> SecretText.read("KEY") |> :public_key.pem_decode()
  end

  test "base64 wrapped onto lines reads the same" do
    wrapped = @json |> Base.encode64() |> String.replace(~r/.{76}/, "\\0\n")
    assert SecretText.read(wrapped <> "\n", "KEY") == @json
  end

  test "plain PEM and JSON, and a secret left unset, stay as they are" do
    for value <- [@pem, "Bag Attributes\n" <> @pem, @json, nil, ""],
        do: assert(SecretText.read(value, "KEY") == value)
  end

  test "anything else stops the app and names the secret, never its value" do
    for value <- ["not a key!", Base.encode64("not a key")] do
      error = assert_raise RuntimeError, fn -> SecretText.read(value, "APPLE_KEY") end
      assert error.message =~ "APPLE_KEY"
      refute error.message =~ value
    end
  end
end
