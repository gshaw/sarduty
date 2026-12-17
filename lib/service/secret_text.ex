defmodule Service.SecretText do
  @moduledoc """
  Reads a multi-line secret from the environment: PEM text or a JSON key file.

  Kamal passes secrets through Docker's env file, which holds one line each, so every line
  break would arrive as the two characters `\\n` and the key wouldn't load. Those secrets
  are stored as base64 instead. PEM and JSON pass through, so plain values work too.
  """

  @doc "The text of `value`, decoded when it is base64. Raises, naming `name`, when it is neither."
  def read(value, _name) when value in [nil, ""], do: value

  def read(value, name) do
    if text?(value), do: value, else: decode(value, name)
  end

  defp decode(value, name) do
    with {:ok, text} <- Base.decode64(value, ignore: :whitespace),
         true <- text?(text) do
      text
    else
      _not_a_key -> raise "#{name} is not PEM text, JSON, or the base64 of one."
    end
  end

  # OpenSSL can write lines of its own above a PEM block. Base64 has neither mark.
  defp text?(value), do: String.contains?(value, ["-----BEGIN", "{"])
end
