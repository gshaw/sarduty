defmodule App.Report do
  @moduledoc """
  Reports (#768): saved queries in a small language, run on one team's records.

  The language is Google Sheets' QUERY language plus four pieces of Salesforce's SOQL:
  `from`, dotted fields to a parent, date ranges, and `:name` values. A query reads one
  team's fields from App.Report.Catalog and nothing else. Clauses after the query draw
  its page (#784): a search box, tiles, filters, sortable headers, and pages. Each pick
  becomes a plain query (App.Report.Picks). See docs/reports.md.
  """

  alias App.Model.Team
  alias App.Report.Catalog
  alias App.Report.Chart
  alias App.Report.Compiler
  alias App.Report.Context
  alias App.Report.Error
  alias App.Report.Parser
  alias App.Report.Picks
  alias App.Report.Query
  alias App.Report.Runner
  alias App.Report.Value
  alias App.Report.View

  @doc """
  Runs `text` on `team`'s records: `{:ok, %App.Report.Result{}}`, or
  `{:error, %App.Report.Error{}}` for a mistake, checked before anything runs. `given`
  holds picked values by name, and the page's picks: every row they keep, not a page, up
  to the most a report shows. `max_rows: :infinity` takes that off, for Download CSV.
  """
  def run(text, %Team{} = team, given \\ %{}, now \\ DateTime.utc_now(), opts \\ []),
    do: run_in(Context.new(team, now), text, given, opts)

  @doc """
  Runs `text` on Coast Range SAR, the made-up team in App.SampleRepo (#816), as run/4
  does on a real team: `{:ok, %App.Report.Result{}}` or `{:error, %App.Report.Error{}}`.
  An agent tries a report here, so it never reads a real team's rows.
  """
  def run_sample(text, given \\ %{}, now \\ App.SampleRepo.now()) do
    case App.SampleRepo.team() do
      nil -> {:error, Error.new(nil, "Coast Range SAR isn't ready. Try again in a minute.")}
      team -> run_in(Context.new(team, now, repo: App.SampleRepo), text, given)
    end
  end

  defp run_in(context, text, given, opts \\ []) do
    with {:ok, query} <- parse(text, context),
         :ok <- check_page(query, context, given),
         {:ok, picks} <- resolve(query, given, context) do
      with {:ok, plan} <-
             query |> Picks.plain(picks) |> Compiler.compile(context, picks.given, opts),
           :ok <- Chart.check(query.chart, plan.columns) do
        Runner.run(plan, context.timezone, context.repo)
      end
    end
  end

  @doc "Checks `text` against `team`'s fields without running it: `{:ok, plan}` or `{:error, error}`."
  def check(text, %Team{} = team, given \\ %{}, now \\ DateTime.utc_now()) do
    context = Context.new(team, now)

    with {:ok, query} <- parse(text, context),
         :ok <- check_page(query, context, given),
         {:ok, picks} <- resolve(query, given, context) do
      with {:ok, plan} <- query |> Picks.plain(picks) |> Compiler.compile(context, picks.given),
           :ok <- Chart.check(query.chart, plan.columns) do
        {:ok, plan}
      end
    end
  end

  @doc """
  The ids of the rows `text` keeps for `given`'s picks, by id: every row, without
  reading the fields it shows, so a count can agree with the list it links to (#784).
  """
  def ids(text, %Team{} = team, given \\ %{}, now \\ DateTime.utc_now()) do
    context = Context.new(team, now)

    with {:ok, query} <- parse(text, context),
         :ok <- check_page(query, context, given),
         {:ok, picks} <- resolve(query, given, context),
         do: run_ids(query, picks, context)
  end

  defp run_ids(query, picks, context) do
    with {:ok, plan} <- query |> ids_plain(picks) |> Compiler.compile(context, picks.given),
         {:ok, result} <- Runner.run(plan, context.timezone, context.repo) do
      {:ok, Enum.map(result.rows, &hd/1)}
    end
  end

  defp ids_plain(query, picks) do
    id = {:field, ["id"], [], query.from_line}
    %{Picks.plain(query, picks) | select: [id], order_by: [{id, :asc}], labels: [], formats: []}
  end

  @doc """
  Runs `text` as a page (#784): `{:ok, %App.Report.View{}}` with one page of rows, the
  total, each tile's count, and each control's menu, or `{:error, %App.Report.Error{}}`.
  `given` is the URL's params: the values, the picks, `q`, `sort`, and `page`. With
  `team_admin?: false` it's a member's page: the catalog's fields and values for members,
  and only the controls that read them.
  """
  def page(text, %Team{} = team, given \\ %{}, now \\ DateTime.utc_now(), opts \\ []),
    do: page_in(Context.new(team, now, opts), text, given)

  @doc """
  page/5 on a context built once (#826), so a page of chart reports, such as the
  Dashboard, reads the team's tags, groups, and years once.
  """
  def page_in(%Context{} = context, text, given \\ %{}) do
    with {:ok, query} <- parse(text, context),
         :ok <- check_page(query, context, given),
         do: view(query, context, given)
  end

  defp view(query, context, given) do
    with {:ok, menus} <- menus(query, given, context),
         {:ok, starts} <- starts(query, given, menus, context) do
      picks = Picks.resolve(query, given, context.today, menus)
      build_view(query, picks, menus, starts, context)
    end
  end

  defp parse(text, context) do
    with {:ok, query} <- Parser.parse(text),
         do: {:ok, query |> visible(context) |> by_id(context)}
  end

  # A record a filter lists is picked by its id (#1106), so `activity = :activity`
  # compares ids, as `activity.id = :activity` does, never titles, which repeat.
  defp by_id(query, context) do
    ids =
      for %{name: name, each: %{expr: expr}} <- query.filters,
          path = Compiler.id_path(query, expr, context),
          into: %{},
          do: {name, {expr, path}}

    if ids == %{}, do: query, else: rewrite_ids(query, ids)
  end

  defp rewrite_ids(query, ids) do
    filters =
      Enum.map(query.filters, fn filter ->
        %{
          filter
          | options: Enum.map(filter.options, &%{&1 | where: by_id_ast(&1.where, ids)}),
            each: filter.each && %{filter.each | where: by_id_ast(filter.each.where, ids)}
        }
      end)

    %{query | where: by_id_ast(query.where, ids), filters: filters}
  end

  defp by_id_ast({:op, op, field, {:value, name, _} = value, line}, ids) when op in [:eq, :ne],
    do: {:op, op, id_field(field, ids[name]), value, line}

  defp by_id_ast({:op, op, {:value, name, _} = value, field, line}, ids) when op in [:eq, :ne],
    do: {:op, op, value, id_field(field, ids[name]), line}

  defp by_id_ast(ast, ids) when is_tuple(ast),
    do: ast |> Tuple.to_list() |> Enum.map(&by_id_ast(&1, ids)) |> List.to_tuple()

  defp by_id_ast(list, ids) when is_list(list), do: Enum.map(list, &by_id_ast(&1, ids))
  defp by_id_ast(other, _ids), do: other

  defp id_field(field, {expr, path}) do
    if Query.same?(field, expr), do: {:field, path, [], Query.line(field)}, else: field
  end

  defp id_field(field, nil), do: field

  # The page without the options, sorts, and search fields that read a field the team may
  # not read, and a filter left with no choices.
  defp visible(%Query{from: from} = query, context) do
    case Catalog.subject(from) do
      nil -> query
      subject -> drop_hidden(query, &Catalog.reads_hidden?(subject, &1, context))
    end
  end

  # A filter that had choices and lost them all goes; one that never had any takes its
  # menu from its value.
  defp drop_hidden(query, hidden?) do
    filters =
      query.filters
      |> Enum.map(&{&1, visible_filter(&1, hidden?)})
      |> Enum.reject(fn {filter, visible} -> no_choices?(visible) and not no_choices?(filter) end)
      |> Enum.map(&elem(&1, 1))

    %{
      query
      | search: Enum.reject(query.search, hidden?),
        filters: filters,
        sorts: Enum.reject(query.sorts, &hidden?.(&1.order))
    }
  end

  defp no_choices?(filter), do: filter.options == [] and filter.each == nil

  defp visible_filter(filter, hidden?) do
    each = filter.each && !hidden?.({filter.each.expr, filter.each.where}) && filter.each

    %{
      filter
      | options: Enum.reject(filter.options, &hidden?.(&1.where)),
        each: each || nil
    }
  end

  # What each control starts on, whatever the URL picks, so a URL leaves it out: the sort
  # without one in the URL, and a required filter's value's own default, such as this year,
  # or its menu's first choice.
  defp starts(query, given, menus, context) do
    sort = Picks.resolve(query, Map.delete(given, "sort"), context.today, menus).sort

    start =
      Picks.resolve(
        query,
        Map.drop(given, Enum.map(query.filters, & &1.name)),
        context.today,
        menus
      )

    with {:ok, values} <- default_values(query, start, context) do
      # A menu's own start, such as its newest activity.
      menu_starts = for {name, {:each, value}} <- start.filters, into: %{}, do: {name, value}
      {:ok, %{sort: sort, values: Map.merge(values, menu_starts)}}
    end
  end

  defp default_values(query, start, context) do
    if Enum.any?(start.filters, &(elem(&1, 1) == :each_default)) do
      with {:ok, plan} <-
             query |> Picks.plain(start) |> Compiler.compile(context, start.given),
           do: {:ok, Map.new(plan.values, &{&1.name, Value.param(&1)})}
    else
      {:ok, %{}}
    end
  end

  defp build_view(query, picks, menus, starts, context) do
    with {:ok, switch} <- switch(query, picks, context),
         {:ok, total, page} <- total(query, picks, switch, context),
         {:ok, result, chart} <- rows(query, picks, page, context) do
      view = %View{
        result: result,
        total: total || length(result.rows),
        page: page,
        switch: switch,
        chart: chart
      }

      {:ok, controls(view, query, picks, menus, starts, context)}
    end
  end

  defp rows(query, picks, page, context) do
    with {:ok, plan} <- rows_plan(query, picks, page, context),
         :ok <- Chart.check(query.chart, plan.columns),
         {:ok, result} <- Runner.run(plan, context.timezone, context.repo),
         {:ok, chart} <- chart(query, picks, page, result, context) do
      {:ok, result, chart}
    end
  end

  # The chart draws every row the picks keep, not one page of them (#826).
  defp chart(%Query{chart: nil}, _picks, _page, _result, _context), do: {:ok, nil}

  # The grid draws the page's own rows, so it reads no more (#1177).
  defp chart(%Query{chart: %{kind: :photos}} = query, _picks, _page, result, context),
    do: Chart.build(query, result, context, %{})

  defp chart(query, picks, page, result, context) do
    plain = Picks.plain(query, picks)

    with {:ok, result} <- all_rows(plain, page, result, picks, context),
         do: Chart.build(plain, result, context, picks.given)
  end

  defp all_rows(_plain, nil, result, _picks, _context), do: {:ok, result}

  defp all_rows(plain, _page, _result, picks, context) do
    with {:ok, plan} <- Compiler.compile(plain, context, picks.given),
         do: Runner.run(plan, context.timezone, context.repo)
  end

  defp controls(view, query, picks, menus, starts, context) do
    activities = activity_menus(query, context)

    filters =
      query.filters
      |> Enum.flat_map(&filter_menu(&1, picks, menus, view.result, starts, context))
      |> Enum.map(&Map.put(&1, :combobox, &1.name in activities))

    defaults = query |> defaults(filters) |> Map.put("sort", starts.sort)

    %{
      view
      | filters: filters,
        defaults: defaults,
        search?: query.search != [],
        q: picks.q,
        sorts: sorts(query, view.result),
        sort: picks.sort,
        values: plain_values(query, view.result),
        period: period(view.result, context),
        picks: picks(picks, query, view.result)
    }
    |> start_on(%{})
  end

  @doc """
  `view` with `starts` as where its controls start, over the query's own, such as the
  picks saved with a report: a pick other than its start stays in the URL (#1137).
  """
  def start_on(%View{} = view, starts) do
    defaults = Map.merge(view.defaults, starts)
    started = fn control -> %{control | default: Map.get(defaults, control.name)} end

    %{
      view
      | defaults: defaults,
        params: Map.reject(view.picks, fn {name, value} -> start?(name, value, defaults) end),
        filters: Enum.map(view.filters, started),
        switch: view.switch && started.(view.switch)
    }
  end

  defp start?("page", 1, _defaults), do: true
  defp start?(name, value, defaults), do: Map.get(defaults, name) == value

  defp period(result, context) do
    case result.values |> Enum.filter(&(&1.kind == :period)) |> Enum.uniq_by(& &1.name) do
      [value] -> Service.Period.days(value.value, context.now, context.timezone)
      _none_or_many -> nil
    end
  end

  # The query's own `:name` values, not the controls'.
  defp plain_values(query, result) do
    owned = ["q" | Enum.map(query.filters, & &1.name)]
    Enum.reject(result.values, &(&1.name in owned))
  end

  # With page, the count of every row first, so the page is never past the last.
  defp total(%Query{page: nil}, _picks, _switch, _context), do: {:ok, nil, nil}

  defp total(query, picks, switch, context) do
    with {:ok, n} <- picked_count(query, picks, switch, context) do
      pages = max(div(n + query.page - 1, query.page), 1)
      number = min(picks.page, pages)

      {:ok, n,
       %App.Page{page_number: number, page_size: query.page, total_pages: pages, total_entries: n}}
    end
  end

  defp rows_plan(query, picks, page, context) do
    query
    |> Picks.plain(picks, page: page && {page.page_number, page.page_size})
    |> Compiler.compile(context, picks.given)
  end

  defp count(plain, picks, context) do
    with {:ok, sql} <- Compiler.count(plain, context, picks.given),
         do: Runner.count(sql, context.repo)
  end

  # The picked tile has already counted every row, search and all (#935).
  defp picked_count(query, picks, %{picked: picked, tiles: tiles}, context) do
    case Enum.find(tiles, &(&1.value == picked)) do
      nil -> count(Picks.plain(query, picks), picks, context)
      tile -> {:ok, tile.count}
    end
  end

  defp picked_count(query, picks, _switch, context),
    do: count(Picks.plain(query, picks), picks, context)

  # Each tile counts its rows with every other pick on, the search too (#935): a search
  # shows on the tiles where its matches are.
  defp switch(query, picks, context) do
    case Enum.find(query.filters, &(&1.kind == :switch)) do
      nil -> {:ok, nil}
      switch -> tiles(query, switch, picks, context)
    end
  end

  defp tiles(query, switch, picks, context) do
    all = if switch.required, do: [], else: [{"all", "All", :all}]
    options = Enum.map(switch.options, &{&1.value, &1.label, {:option, &1}})

    with {:ok, tiles} <- counts(all ++ options, query, picks, context) do
      pick = picks.filters[switch.name]

      {:ok,
       %{
         name: switch.name,
         label: switch.label,
         picked: Picks.value(pick) || "all",
         default: switch_default(switch),
         tiles: tiles,
         options: menu_options(switch, pick, [])
       }}
    end
  end

  defp switch_default(switch) do
    cond do
      switch.default -> switch.default
      switch.required -> hd(switch.options).value
      true -> "all"
    end
  end

  # A menu's choices: All first unless it's required, the options, several picked at
  # once as one more ("Active or away"), then each value.
  defp menu_options(filter, pick, each) do
    all = if filter.required, do: [], else: [{"All", "all"}]
    options = Enum.map(filter.options, &{&1.label, &1.value})
    all ++ options ++ several(pick) ++ each
  end

  defp several({:options, options} = pick) do
    [first | rest] = Enum.map(options, & &1.label)
    [{Enum.join([first | Enum.map(rest, &String.downcase/1)], " or "), Picks.value(pick)}]
  end

  defp several(_pick), do: []

  # One pass counts every tile; a query that groups counts each tile's groups on its own.
  defp counts(tiles, query, picks, context) do
    base = Picks.plain(query, picks, switch: :all)
    wheres = Enum.map(tiles, fn {_value, _label, pick} -> tile_where(pick) end)

    case Compiler.counts(base, wheres, context, picks.given) do
      {:ok, sql} ->
        with {:ok, ns} <- Runner.counts(sql, context.repo) do
          {:ok,
           Enum.zip_with(tiles, ns, fn {value, label, _pick}, n ->
             %{value: value, label: label, count: n}
           end)}
        end

      :grouped ->
        each_count(tiles, query, picks, context)

      error ->
        error
    end
  end

  defp tile_where(:all), do: nil
  defp tile_where({:option, option}), do: option.where

  defp each_count(tiles, query, picks, context) do
    tiles
    |> Enum.reverse()
    |> Enum.reduce_while({:ok, []}, fn {value, label, pick}, {:ok, acc} ->
      plain = Picks.plain(query, picks, switch: pick)

      case count(plain, picks, context) do
        {:ok, n} -> {:cont, {:ok, [%{value: value, label: label, count: n} | acc]}}
        error -> {:halt, error}
      end
    end)
  end

  # A menu of activities, members, or items runs long, 414 incidents on one team, so it's
  # one to type into.
  defp activity_menus(query, context),
    do:
      for(
        %{name: name, each: %{expr: expr}} <- query.filters,
        Compiler.id_path(query, expr, context),
        do: name
      )

  defp filter_menu(%{kind: :switch}, _picks, _menus, _result, _starts, _context), do: []

  defp filter_menu(filter, picks, menus, result, starts, context) do
    pick = picks.filters[filter.name]
    period? = Map.get(menus, filter.name) == :period
    picked = picked(pick, filter.name, result)
    default = filter_default(filter, context, starts, period?)

    options =
      if period?,
        do: period_menu(picked, default, context),
        else: menu_options(filter, pick, Map.get(menus, filter.name, []))

    [
      %{
        name: filter.name,
        label: filter.label,
        picked: picked,
        default: default,
        more: filter.more,
        period: period?,
        dates: if(period?, do: Service.Period.parse_dates(picked)),
        options: options
      }
    ]
  end

  # Its default stays listed while another choice is picked, as a way back (#1137).
  defp period_menu(picked, default, context),
    do:
      Service.Period.report_menu(
        picked,
        context.years,
        [picked, default],
        context.now,
        context.timezone
      )

  # What a pick shows: a required filter with nothing picked shows the value's default.
  defp picked(:each_default, name, result), do: value_param(result, name)
  defp picked(pick, _name, _result), do: Picks.value(pick)

  defp value_param(result, name) do
    case Enum.find(result.values, &(&1.name == name)) do
      nil -> nil
      value -> Value.param(value)
    end
  end

  defp filter_default(filter, context, starts, period?) do
    cond do
      filter.default == :this_year -> Integer.to_string(context.today.year)
      filter.default -> filter.default
      period? -> Integer.to_string(context.today.year)
      not filter.required -> "all"
      filter.options != [] -> hd(filter.options).value
      true -> Map.get(starts.values, filter.name)
    end
  end

  defp defaults(query, filters) do
    switch = for %{kind: :switch} = s <- query.filters, into: %{}, do: {s.name, switch_default(s)}

    filters |> Map.new(&{&1.name, &1.default}) |> Map.merge(switch)
  end

  defp picks(picks, query, result) do
    values = Map.new(result.values, &{&1.name, Value.param(&1)})

    controls =
      for filter <- query.filters, value = Picks.value(picks.filters[filter.name]), into: %{} do
        {filter.name, value}
      end

    values
    |> Map.merge(controls)
    |> Map.merge(%{"q" => picks.q, "sort" => picks.sort, "page" => picks.page})
    |> Map.reject(fn {_name, value} -> value in [nil, ""] end)
  end

  # Header sorts by column: a sort belongs to the column with its label, or the one that
  # shows its first field.
  defp sorts(%Query{sorts: []}, _result), do: %{}

  defp sorts(query, result) do
    columns = query.select |> Enum.zip(result.columns) |> Enum.with_index()

    Map.new(query.sorts, fn sort ->
      {_, i} = Enum.find(columns, &sort_column?(sort, &1))
      {i, arrows(sort)}
    end)
  end

  defp sort_column?(sort, {{ast, column}, _i}) do
    [{first, _} | _] = sort.order

    String.downcase(sort.label) == String.downcase(column.label || "") or
      Query.same?(first, ast)
  end

  defp arrows(sort) do
    case Picks.written(sort) do
      :asc -> [{"↑", sort.value}, {"↓", sort.value <> "-"}]
      :desc -> [{"↓", sort.value}, {"↑", sort.value <> "-"}]
    end
  end

  # Each filter's `each` values, read once per page, and the menus of the values that
  # filters without choices of their own name.
  defp menus(query, given, context) do
    filters = Enum.filter(query.filters, & &1.each)
    each_menus(query, filters, value_menus(query, given, context), context)
  end

  # A required menu with nothing picked, or a pick it no longer has, starts on its first
  # choice, as its page does, so a run without the page, such as Download CSV, reads the
  # same rows.
  # A period's pick is checked as the page checks it (#1137).
  defp resolve(query, given, context) do
    filters = Enum.filter(query.filters, &(&1.required and &1.each != nil and &1.options == []))
    periods = query |> value_menus(given, context) |> Map.filter(&(elem(&1, 1) == :period))

    with {:ok, menus} <- each_menus(query, filters, periods, context),
         do: {:ok, Picks.resolve(query, given, context.today, menus)}
  end

  defp each_menus(query, filters, menus, context) do
    Enum.reduce_while(filters, {:ok, menus}, fn filter, {:ok, acc} ->
      case each_menu(query, filter, context) do
        {:ok, menu} -> {:cont, {:ok, Map.put(acc, filter.name, menu)}}
        {:error, error} -> {:halt, {:error, Error.in_part(error, "filter #{filter.name}")}}
      end
    end)
  end

  # A value's own choices but its All, which the menu adds unless the filter is required.
  # A period's is `:period`: its menu depends on its pick (#1137), as a period argument's
  # years do.
  defp value_menus(query, given, context) do
    case Enum.filter(query.filters, &no_choices?/1) do
      [] ->
        %{}

      filters ->
        names = Enum.map(filters, & &1.name)
        {:ok, plan} = query |> Picks.clear() |> Compiler.compile(context, Map.take(given, names))

        for %Value{name: name} = value <- plan.values, name in names, into: %{} do
          {name, value_menu(value)}
        end
    end
  end

  defp value_menu(%Value{kind: :period}), do: :period
  defp value_menu(%Value{choices: choices}), do: Enum.reject(choices, &(elem(&1, 1) == "all"))

  defp each_menu(query, filter, context) do
    case query
         |> Picks.clear()
         |> Compiler.values(filter.each.expr, filter.each.where, context) do
      {:ok, {:choices, choices}} ->
        {:ok, choices}

      {:ok, {:records, sql, kind}} ->
        record_menu(sql, kind, context)

      {:ok, {:sql, sql, type}} ->
        sql_menu(sql, type, context)

      error ->
        error
    end
  end

  defp record_menu(sql, kind, context) do
    with {:ok, records} <- Runner.records(sql, context.repo),
         do: {:ok, record_choices(records, kind, context)}
  end

  defp sql_menu(sql, type, context) do
    with {:ok, values} <- Runner.values(sql, type, context.repo),
         do: {:ok, each_choices(values, type, context)}
  end

  defp record_choices(records, :activity, context),
    do:
      records
      |> Enum.sort_by(fn {_id, _text, started} -> started end, {:desc, DateTime})
      |> Enum.map(fn {id, text, started} ->
        {"#{text} · #{Service.Format.date_short(started, context.timezone)}", to_string(id)}
      end)

  defp record_choices(records, kind, _context) when kind in [:member, :item],
    do:
      records
      |> Enum.sort_by(fn {_id, name, _} -> String.downcase(name) end)
      |> Enum.map(fn {id, name, _} -> {name, to_string(id)} end)

  defp each_choices(values, :year, context),
    do:
      [context.today.year | values]
      |> Enum.uniq()
      |> Enum.sort(:desc)
      |> Enum.map(&{Integer.to_string(&1), Integer.to_string(&1)})

  defp each_choices(values, :month, _context),
    do: values |> Enum.sort() |> Enum.map(&{Runner.month_name(&1), Integer.to_string(&1)})

  defp each_choices(values, :quarter, _context),
    do: values |> Enum.sort() |> Enum.map(&{"Q#{&1}", Integer.to_string(&1)})

  defp each_choices(values, :number, _context),
    do: values |> Enum.sort() |> Enum.map(&{Service.Format.number(&1), to_string(&1)})

  defp each_choices(values, _type, _context),
    do: values |> Enum.sort_by(&String.downcase/1) |> Enum.map(&{&1, &1})

  # Every part of the page is checked as the query's own is, before anything runs, and
  # a mistake names its part: "Line 5, option draft: …".
  defp check_page(%Query{} = query, context, given) do
    if Query.page_clauses?(query), do: check_parts(query, context, given), else: :ok
  end

  defp check_parts(query, context, given) do
    base = Picks.clear(query)

    with {:ok, plan} <- Compiler.compile(base, context, given),
         :ok <- check_choices(query, plan),
         :ok <- check_required(query, plan),
         :ok <- check_periods(query, plan),
         :ok <- check_search(base, query, context, given),
         :ok <- check_filters(base, query, context, given) do
      check_sorts(base, query, plan, context, given)
    end
  end

  # A filter without options or each must name a value a field takes, whose menu it
  # shows, as `filter when 'Period'` does for `on_team(:when)`.
  defp check_choices(query, plan) do
    values =
      for %Value{kind: kind, name: name} <- plan.values, kind in [:choice, :period], do: name

    case Enum.find(query.filters, &(no_choices?(&1) and &1.name not in values)) do
      nil ->
        :ok

      filter ->
        {:error,
         Error.new(
           filter.line,
           "Write an option or each under #{filter.kind} #{filter.name}, or pass :#{filter.name} to a field, such as on_team(:#{filter.name})."
         )}
    end
  end

  # A period has no All, so its filter needs no required (#1137).
  defp check_required(query, plan) do
    read = values_read(Picks.clear(query)) -- periods(plan)

    case Enum.find(query.filters, &(not &1.required and &1.name in read)) do
      nil ->
        :ok

      filter ->
        {:error,
         Error.new(
           filter.line,
           "Write required after #{filter.kind} #{filter.name}: the query reads :#{filter.name}, so it always needs a pick."
         )}
    end
  end

  defp check_periods(query, plan) do
    periods = periods(plan)

    case Enum.find(query.filters, &(&1.name in periods and not period_default?(&1.default))) do
      nil ->
        :ok

      filter ->
        {:error,
         Error.new(
           filter.line,
           "Start #{filter.name} on a period, such as '12mo', '2026', or '2025-12-01..2026-11-30'."
         )}
    end
  end

  defp period_default?(nil), do: true
  defp period_default?(:this_year), do: true
  defp period_default?(default), do: Service.Period.report?(default)

  defp periods(plan), do: for(%Value{kind: :period, name: name} <- plan.values, do: name)

  # The `:name` values a query compares with, not those a field takes as an argument.
  defp values_read(query) do
    [
      query.select,
      query.where,
      query.group_by,
      query.pivot,
      Enum.map(query.order_by, &elem(&1, 0))
    ]
    |> List.flatten()
    |> Enum.flat_map(&names/1)
  end

  defp names({:value, name, _line}), do: [name]
  defp names({:field, _path, _args, _line}), do: []
  defp names(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> Enum.flat_map(&names/1)
  defp names(list) when is_list(list), do: Enum.flat_map(list, &names/1)
  defp names(_other), do: []

  defp check_search(_base, %{search: []}, _context, _given), do: :ok

  defp check_search(base, query, context, given) do
    picks = %Picks{q: "x"}
    plain = Picks.plain(%{base | search: query.search, search_line: query.search_line}, picks)
    part(Compiler.compile(plain, context, Map.put(given, "q", "x")), "search")
  end

  defp check_filters(base, query, context, given) do
    Enum.reduce_while(query.filters, :ok, fn filter, :ok ->
      case check_filter(base, filter, context, given) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp check_filter(base, filter, context, given) do
    options =
      for %{where: where} = option <- filter.options, where != nil do
        {where, Map.put(given, filter.name, option.value), "option #{option.value}"}
      end

    each =
      if filter.each && filter.each.where,
        do: [{filter.each.where, Map.delete(given, filter.name), "filter #{filter.name}"}],
        else: []

    with :ok <- check_each(base, filter, context) do
      check_wheres(base, options ++ each, context)
    end
  end

  defp check_each(_base, %{each: nil}, _context), do: :ok

  defp check_each(base, filter, context),
    do:
      part(
        Compiler.values(base, filter.each.expr, filter.each.where, context),
        "filter #{filter.name}"
      )

  defp check_wheres(base, wheres, context) do
    Enum.reduce_while(wheres, :ok, fn {where, given, part}, :ok ->
      plain = %{base | where: and_where(base.where, where)}

      case part(Compiler.compile(plain, context, given), part) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp and_where(nil, where), do: where
  defp and_where(base, where), do: {:op, :and, base, where, Query.line(where)}

  defp check_sorts(base, query, plan, context, given) do
    Enum.reduce_while(query.sorts, :ok, fn sort, :ok ->
      with :ok <-
             part(
               Compiler.compile(%{base | order_by: sort.order}, context, given),
               "sort #{sort.value}"
             ),
           :ok <- sort_column(sort, base, plan) do
        {:cont, :ok}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp sort_column(sort, base, plan) do
    columns = base.select |> Enum.zip(plan.columns) |> Enum.with_index()

    if Enum.any?(columns, &sort_column?(sort, &1)) do
      :ok
    else
      labels = Enum.map_join(plan.columns, ", ", &"'#{&1.label}'")

      {:error,
       %Error{
         line: sort.line,
         part: "sort #{sort.value}",
         message: "Label it like the column it sorts, one of #{labels}, or show its field."
       }}
    end
  end

  defp part({:ok, _plan}, _part), do: :ok
  defp part({:error, error}, part), do: {:error, Error.in_part(error, part)}
end
