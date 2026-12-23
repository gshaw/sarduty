defmodule Service.StringHelpers do
  @moduledoc """
    Useful functions for working with strings.
  """

  alias Floki
  alias Service.Like

  def no_break_space, do: " "

  @doc """
  Whether `text` has `search` in it, ignoring case and accents. A blank search matches everything,
  for searching a short list held in memory.
  """
  def matches?(_text, search) when search in [nil, ""], do: true
  def matches?(nil, _search), do: false

  def matches?(text, search),
    do: text |> Like.fold() |> String.contains?(Like.fold(search))

  def strip_html(html) do
    html
    |> Floki.parse_fragment!()
    |> Floki.text()
    |> String.trim()
  end

  @doc """
  Truncate the string to a given length.
  """
  def truncate(text, opts \\ []) do
    max_length = opts[:max_length] || 50
    omission = opts[:omission] || "…"

    cond do
      is_nil(text) ->
        nil

      not String.valid?(text) ->
        text

      String.length(text) < max_length ->
        text

      true ->
        length_with_omission = max_length - String.length(omission)

        "#{String.slice(text, 0, length_with_omission)}#{omission}"
    end
  end

  def to_filename(text) do
    String.replace(text, ~r/\s+/, "_")
  end
end
