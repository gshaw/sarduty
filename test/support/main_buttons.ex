defmodule Web.MainButtons do
  @moduledoc """
  Checks a rendered page against /styles/page-actions: at most one blue action row button,
  and none on a page that shows a blue or green button of its own. The page source can't
  tell, since a row's `primary` and the page's own buttons each depend on what shows.
  """

  @own_task ".filter-bar-done, .action-bar, dialog"

  def problems(html) do
    page = html |> Floki.parse_document!() |> Floki.filter_out(@own_task)
    blue = Floki.find(page, ".page-actions .btn-primary")

    others =
      page |> Floki.filter_out(".page-actions") |> Floki.find(".btn-primary, .btn-success")

    Enum.filter(
      [
        length(blue) > 1 and "#{length(blue)} blue row buttons: #{words(blue)}",
        blue != [] and others != [] and "a blue #{words(blue)} beside #{words(others)}"
      ],
      &is_binary/1
    )
  end

  defp words(nodes), do: Enum.map_join(nodes, ", ", &(&1 |> Floki.text() |> String.trim()))
end
