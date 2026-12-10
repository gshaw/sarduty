defmodule App.Report.Photo do
  @moduledoc """
  A `photo` cell (#1177): the member it's of, and `version`, when SAR Duty last changed
  their photo as Unix seconds (0 when it never did), or nil when the team's records have
  no accepted photo of them. A photo waiting for a team admin is none.
  """

  defstruct [:member_id, :version]

  @doc ~s(The cell from its SQL text, `"12:1765000000"`, `"12:0"`, or `"12:"` for none.)
  def parse(text) when is_binary(text) do
    [id, version] = String.split(text, ":", parts: 2)
    %__MODULE__{member_id: String.to_integer(id), version: version(version)}
  end

  defp version(""), do: nil
  defp version(text), do: String.to_integer(text)
end
