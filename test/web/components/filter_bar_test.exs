defmodule Web.Components.FilterBarTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import Web.Components.FilterBar

  test "range says which rows a page shows" do
    page = %App.Page{page_number: 2, page_size: 50, total_entries: 1912, total_pages: 39}
    assert range(page) == "51–100 of 1,912"
  end

  test "the last page ends at the last row" do
    page = %App.Page{page_number: 5, page_size: 50, total_entries: 212, total_pages: 5}
    assert range(page) == "201–212 of 212"
  end

  # The count was at one end of the line and the page's rows at the other. Now the line is
  # one phrase from the leading edge, so the count is in the same place on every table.
  describe "the line under the bar" do
    setup do
      %{
        form: to_form(%{"q" => "radio"}, as: :filter),
        pages: %App.Page{page_number: 1, page_size: 50, total_entries: 212, total_pages: 5},
        one_page: %App.Page{page_number: 1, page_size: 50, total_entries: 12, total_pages: 1}
      }
    end

    test "is the count alone on one page", assigns do
      html =
        rendered_to_string(~H"""
        <.filter_bar for={@form} id="bar" count="12 activities" page={@one_page} />
        """)

      assert html =~ ~s(<span class="table-summary-count">12 activities</span>)
    end

    test "says which rows the page shows in the same phrase", assigns do
      html =
        rendered_to_string(~H"""
        <.filter_bar for={@form} id="bar" count="212 activities" page={@pages} />
        """)

      assert html =~ ~s(<span class="table-summary-count">1–50 of 212 activities</span>)
    end

    test "leaves the count to the tile under a stat switch, and keeps the rows", assigns do
      html =
        rendered_to_string(~H"""
        <.filter_bar for={@form} id="bar" count="212 activities" page={@pages} repeats />
        """)

      assert html =~ ~r{<span[^>]*>1–50 of 212</span>}
      refute html =~ "table-summary-count"

      html =
        rendered_to_string(~H"""
        <.filter_bar for={@form} id="bar" count="12 activities" page={@one_page} repeats />
        """)

      refute html =~ "table-summary"
    end

    test "puts Clear after the count, with nothing at the far end", assigns do
      html =
        rendered_to_string(~H"""
        <.filter_bar for={@form} id="bar" count="212 activities" page={@pages} clear="/list">
          <:search field={@form[:q]} />
        </.filter_bar>
        """)

      assert html =~
               ~r{1–50 of 212 activities</span>\s*</span>\s*<a [^>]*class="link"[^>]*>Clear search</a>\s*</div>}
    end
  end
end
