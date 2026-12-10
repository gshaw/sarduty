defmodule Web.Components.ReportPhotos do
  @moduledoc """
  A report that ends in `show as photos` (#1177), drawn as a grid in place of its table:
  each row's photo, a link to the member's ID card tab, with the row's other columns as
  the words under it. A member with no accepted photo shows an empty face, the ID card's
  oval, so the gaps show before cards are printed.
  """
  use Web, :function_component

  alias App.Report.Photo
  alias Web.Components.ReportTable

  attr :id, :string, required: true
  attr :result, App.Report.Result, required: true
  attr :records, :map, required: true, doc: "from App.ViewData.ReportRecords.load/3"
  attr :team, :any, required: true

  def report_photos(assigns) do
    index = Enum.find_index(assigns.result.columns, &(&1.type == :photo))
    words = assigns.result.columns |> Enum.with_index() |> Enum.reject(&(elem(&1, 1) == index))

    tiles =
      assigns.result.rows
      |> Enum.with_index()
      |> Enum.map(fn {cells, i} -> tile(cells, i, index, words, assigns) end)

    assigns = assign(assigns, tiles: tiles)

    ~H"""
    <ul id={@id} class="photo-grid">
      <li :for={tile <- @tiles} id={"#{@id}-#{tile.key}"}>
        <.link :if={tile.path} navigate={tile.path} class="photo-grid-link">
          <.picture id={"#{@id}-#{tile.key}-photo"} src={tile.src} />
          <span :for={line <- tile.lines} class="photo-grid-line">{line}</span>
        </.link>
        <div :if={!tile.path} class="photo-grid-link">
          <.picture id={"#{@id}-#{tile.key}-photo"} src={tile.src} />
          <span :for={line <- tile.lines} class="photo-grid-line">{line}</span>
        </div>
      </li>
    </ul>
    """
  end

  attr :id, :string, required: true
  attr :src, :string, default: nil

  defp picture(%{src: nil} = assigns) do
    ~H"""
    <span id={@id} class="photo-grid-picture photo-grid-empty">
      <svg viewBox="0 0 100 100" aria-hidden="true">
        <ellipse cx="50" cy="40" rx="21" ry="26" />
      </svg>
      <span class="sr-only">No photo</span>
    </span>
    """
  end

  defp picture(assigns) do
    ~H"""
    <span id={@id} class="photo-grid-picture">
      <img id={"#{@id}-img"} src={@src} alt="" loading="lazy" data-hide-on-error />
    </span>
    """
  end

  defp tile(cells, i, index, words, assigns) do
    photo = Enum.at(cells, index)

    %{
      key: i,
      src: photo && Web.MemberPhoto.report_path(assigns.team, photo),
      path: card_path(assigns.team, photo),
      lines: lines(cells, words, assigns)
    }
  end

  defp lines(cells, words, assigns) do
    words
    |> Enum.map(fn {column, j} ->
      cells |> Enum.at(j) |> ReportTable.cell_text(column, assigns.records, assigns.team)
    end)
    |> Enum.reject(&(&1 == ""))
  end

  defp card_path(team, %Photo{member_id: id}), do: ~p"/teams/#{team}/members/#{id}/card"
  defp card_path(_team, nil), do: nil
end
