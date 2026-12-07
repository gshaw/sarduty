defmodule Service.Random do
  @moduledoc """
    Generates random data.
  """

  def hex(n \\ 16) do
    random_bytes = :crypto.strong_rand_bytes(n)
    Base.encode16(random_bytes, case: :lower)
  end
end
