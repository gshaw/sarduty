# Base64 in a text column: cloak_ecto's own type crashed on nil when the app ran on
# SQLite, and every stored value has this shape.

defmodule App.Field.EncryptedString do
  use Ecto.Type

  # Database column must be type :text (not :binary)
  def type, do: :string

  def cast(value), do: {:ok, value}

  def dump(nil), do: {:ok, nil}

  def dump(value) do
    with {:ok, encrypted} <- App.Vault.encrypt(value) do
      {:ok, Base.encode64(encrypted)}
    end
  end

  def load(nil), do: {:ok, nil}

  def load(value) do
    with {:ok, decoded} <- Base.decode64(value) do
      App.Vault.decrypt(decoded)
    end
  end
end
