defmodule Web.SelectTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import Web.Components.Core
  import Web.Components.FilterBar, only: [filter_menu: 1]

  # One answer from a list is `<.input type="select">`, or `<.filter_menu>` for a menu
  # with its label inside it. Each draws a select up to 12 options and the combobox past
  # that (/styles/forms#select), so nobody decides and a team's list can grow. A page
  # that writes its own `<select>`, or its own count, is outside the rule: it is listed
  # here with why its list stays short.

  @own_select %{
    "lib/web/components/core.ex" => {2, "the select and the combobox themselves"},
    "lib/web/components/filter_bar.ex" => {1, "the filter menu itself"},
    "lib/web/components/group_rule.ex" =>
      {1, "the three kinds of rule, written beside it, in a row of small controls"},
    "lib/web/live/activity_org_form_live.ex" =>
      {1, "a form's own choices, one select on each row of a table"}
  }

  defp files do
    "lib/web/**/*.{ex,heex}"
    |> Path.wildcard()
    |> Enum.reject(&String.starts_with?(&1, "lib/web/controllers/style_guide_html/"))
  end

  defp count(path, pattern), do: length(Regex.scan(pattern, File.read!(path)))

  test "no page writes its own <select>" do
    found = for path <- files(), n = count(path, ~r/<select\s/), n > 0, into: %{}, do: {path, n}
    listed = Map.new(@own_select, fn {path, {n, _why}} -> {path, n} end)

    assert found == listed, """
    A <select> outside the rule, or a list entry that no longer matches.

    Write <.input type="select"> or <.filter_menu>, which become a combobox past 12
    options by themselves. A select that must stay its own goes in @own_select with why
    its list stays short.

    #{inspect(Map.to_list(found) -- Map.to_list(listed), pretty: true)}
    """
  end

  @ternary ~r/"combobox"[^\n]*else:\s*"select"|"select"[^\n]*else:\s*"combobox"/
  @count ~r/(?:length|\w*count\w*)\([^\n]{0,80}?\)\s*[<>]=?\s*(?:\d+|@\w+)/

  # A count of options within a few lines of "combobox", either side, as in a helper
  # named for it that a branch further down calls.
  defp picks_by_count?(source) do
    source =~ @ternary or
      @count
      |> Regex.scan(source, return: :index)
      |> Enum.any?(fn [{at, len}] ->
        from = max(at - 300, 0)

        binary_part(source, from, min(byte_size(source) - from, at - from + len + 300)) =~
          "combobox"
      end)
  end

  test "the count check catches the thresholds this rule replaced" do
    assert picks_by_count?(~S"""
           defp menu(%{period: true} = filter, _combobox) do
             if period_combobox?(filter.options),
               do: Map.put(filter, :type, "combobox"),
               else: Map.merge(filter, %{type: "select", options: period_lines(filter.options)})
           end

           def period_combobox?(choices), do: length(choices) > 12
           """)

    assert picks_by_count?(~S"""
           <.input type={if length(@options) > 10, do: "combobox", else: "select"} />
           """)

    refute picks_by_count?(~S"""
           if filter.name in combobox,
             do: Map.put(filter, :type, "combobox"),
             else: Map.put(filter, :type, "select")
           """)
  end

  test "no page picks between a select and a combobox itself" do
    found =
      for path <- files(),
          path != "lib/web/components/core.ex",
          picks_by_count?(File.read!(path)),
          do: path

    assert found == [], """
    These pick a select or a combobox by their own count:

    #{Enum.join(found, "\n")}

    Write type="select". Core.long_list?/1 is the one place that counts.
    """
  end

  describe "<.input type=\"select\">" do
    defp field(assigns) do
      ~H"""
      <.input
        type="select"
        id="pick"
        name="pick"
        label="Pick"
        options={@options}
        value={@value}
        prompt={assigns[:prompt]}
        multiple={assigns[:multiple] || false}
      />
      """
      |> rendered_to_string()
      |> LazyHTML.from_fragment()
    end

    defp any?(document, selector), do: document |> LazyHTML.query(selector) |> Enum.any?()

    defp values(document, selector),
      do: document |> LazyHTML.query(selector) |> LazyHTML.attribute("value")

    defp numbers(n), do: Enum.map(1..n, &{"Item #{&1}", &1})

    test "12 options are a select, and 13 the combobox with the same name" do
      short = field(%{options: numbers(12), value: 3})
      assert any?(short, "select#pick[name=pick]")
      refute any?(short, "#pick-combobox")

      long = field(%{options: numbers(13), value: 3})
      assert any?(long, "#pick-combobox")
      assert any?(long, "input#pick[role=combobox]")
      assert any?(long, "select#pick-select[name=pick]")
      assert values(long, "#pick-select option[selected]") == ["3"]
    end

    test "with no empty choice it has none, and keeps its pick as the select did" do
      long = field(%{options: numbers(13), value: nil})

      assert any?(long, "#pick-combobox[data-keep-pick]")
      refute any?(long, "#pick-combobox[data-clearable]")
      assert length(values(long, "#pick-select option")) == 13
      refute "" in values(long, "#pick-select option")
    end

    test "a prompt is its empty choice, listed first and shown while nothing is picked" do
      long = field(%{options: numbers(13), value: nil, prompt: "Select an answer"})

      assert any?(long, "#pick-combobox[data-clearable][data-keep-pick]")
      assert any?(long, ~s(input#pick[placeholder="Select an answer"]))
      assert hd(values(long, "#pick-select option")) == ""
      assert length(values(long, "#pick-select option")) == 14
    end

    test "an option with a blank value, such as None, is its empty choice" do
      long = field(%{options: [{"None", ""} | numbers(13)], value: ""})

      assert any?(long, "#pick-combobox[data-clearable][data-keep-pick]")
      assert any?(long, ~s(input#pick[placeholder="None"]))
      assert long |> values("#pick-select option") |> Enum.count(&(&1 == "")) == 1
    end

    test "a blank prompt leaves it empty to start, with no choice named" do
      long = field(%{options: numbers(13), value: nil, prompt: ""})

      refute any?(long, "#pick-combobox[data-clearable]")
      assert any?(long, "#pick-combobox[data-keep-pick]")
      assert hd(values(long, "#pick-select option")) == ""
    end

    test "groups count by their options, and a select's lines don't count" do
      grouped = [{"Places", numbers(6)}, :hr, {"Members", numbers(6)}]
      assert any?(field(%{options: grouped, value: nil}), "select#pick")

      longer = [{"Places", numbers(6)}, :hr, {"Members", numbers(7)}]
      long = field(%{options: longer, value: nil})
      assert any?(long, "#pick-combobox")
      assert long |> LazyHTML.query("#pick-select optgroup") |> Enum.count() == 2
      refute any?(long, "#pick-select hr")
    end

    test "a select that takes many answers stays a select" do
      assert any?(field(%{options: numbers(30), value: [], multiple: true}), "select#pick")
    end
  end

  describe "<.filter_menu>" do
    defp menu(assigns) do
      ~H"""
      <.filter_menu
        id="kind"
        name="kind"
        label="Kind"
        options={@options}
        value={@value}
        combobox={assigns[:combobox] || false}
      />
      """
      |> rendered_to_string()
      |> LazyHTML.from_fragment()
    end

    test "12 options are a select, and 13 a combobox listing All that keeps its pick" do
      assert any?(menu(%{options: [{"All", "all"} | numbers(11)], value: "all"}), "select#kind")

      long = menu(%{options: [{"All", "all"} | numbers(12)], value: "all"})
      assert any?(long, ".filter-menu-combobox #kind-combobox[data-keep-pick]")
      assert values(long, "#kind-select option[selected]") == ["all"]
    end

    test "a blank All is the combobox's empty choice" do
      long = menu(%{options: [{"All", ""} | numbers(12)], value: nil})

      assert any?(long, "#kind-combobox[data-clearable]")
      assert any?(long, ~s(input#kind[placeholder="All"]))
    end

    test "combobox makes it one however short, with All as its empty choice" do
      short = menu(%{options: numbers(3), value: nil, combobox: true})

      assert any?(short, "#kind-combobox[data-clearable]")
      assert any?(short, ~s(input#kind[placeholder="All"]))
      assert values(short, "#kind-select option") == ["", "1", "2", "3"]
    end
  end
end
