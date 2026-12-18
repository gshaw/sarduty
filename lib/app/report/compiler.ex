defmodule App.Report.Compiler do
  @moduledoc """
  Checks a parsed query against the catalog and turns it into SQL (#768).

  Every name in a query is checked against App.Report.Catalog before anything runs, and
  a mistake names its line and the closest field (App.Report.Expr). The SQL reads the
  subject's source, a subquery already scoped to the team, joined to the sources of the
  parents it names. Names in the SQL come only from the catalog, and every value a query
  writes is a parameter.

  Text matches ignore case. Dates are the team's: `year(started_at)`, `TODAY`, and
  `date '2026-01-01'` are days in its time zone (App.Report.LocalTime).
  """

  import Ecto.Query, only: [from: 2, subquery: 1]

  alias App.Report.Catalog
  alias App.Report.Context
  alias App.Report.Error
  alias App.Report.Expr
  alias App.Report.Formats
  alias App.Report.Plan
  alias App.Report.Query
  alias App.Report.Source
  alias App.Report.SQL
  alias App.Report.Subject
  alias Service.Format

  @max_rows 5_000
  @max_pivot 12
  @by_id [:activity, :member, :item]

  @doc "The most rows a report shows."
  def max_rows, do: @max_rows

  @doc "The most columns a pivot makes."
  def max_pivot, do: @max_pivot

  @doc """
  `{:ok, %Plan{}}`, or `{:error, %Error{}}` for the first mistake. `given` holds the
  picked values by name, as text; a value not given gets its default (App.Report.Value).
  With `max_rows: :infinity` it gives every row, past the most a page shows, for Download
  CSV (#1241): the query's own limit still holds.
  """
  def compile(%Query{} = query, %Context{} = context, given \\ %{}, opts \\ []) do
    max_rows = Keyword.get(opts, :max_rows, @max_rows)
    with_subject(query, context, given, &plan(query, Map.put(&1, :max_rows, max_rows)))
  end

  @doc """
  `{:ok, [%{text, type}]}`, one for each item in select, for a query checked as `compile/3`
  checks it but with no SQL: a document's report (App.Document, #918), whose rows are
  read when it prints. Nothing here reads the database.
  """
  def select_columns(%Query{} = query, %Context{} = context, given \\ %{}) do
    with_subject(query, context, given, fn st ->
      parts = parts(query, st)
      check(query, parts)

      {:ok,
       query.select
       |> Enum.zip(parts.select)
       |> Enum.map(fn {ast, e} -> %{text: Query.text(ast), type: e.type} end)}
    end)
  end

  @doc """
  `{:ok, {sql, params}}` that counts the rows `query` gives: groups when it groups, rows
  otherwise. For the page's total and its tiles (#784).
  """
  def count(%Query{} = query, %Context{} = context, given \\ %{}) do
    with_subject(query, context, given, fn st ->
      parts = parts(query, st)
      check(query, parts)
      {:ok, SQL.join([{"SELECT COUNT(*) FROM (", []}, count_inner(query, parts, st), {")", []}])}
    end)
  end

  # Rows that don't group are counted by their where alone: a column the query only shows,
  # and the join it needs, can't change how many rows there are.
  defp count_inner(query, parts, st) do
    if grouped?(query, parts) do
      SQL.join([
        {"SELECT ", []},
        select_list(parts, false),
        from_sql(st.subject, used(parts), st.context),
        where_sql(parts.where),
        group_by(parts)
      ])
    else
      SQL.join([
        {"SELECT 1", []},
        from_sql(st.subject, List.wrap(parts.where), st.context),
        where_sql(parts.where)
      ])
    end
  end

  @doc """
  `{:ok, {sql, params}}` for one row that counts the rows `query` gives under each of
  `wheres`, in one pass: a condition's rows, or every row for nil. For the page's tiles
  (#784). `:grouped` when the query groups, as a tile then counts groups.
  """
  def counts(%Query{} = query, wheres, %Context{} = context, given \\ %{}) do
    with_subject(query, context, given, fn st ->
      parts = parts(query, st)
      check(query, parts)

      if grouped?(query, parts), do: :grouped, else: {:ok, counts_sql(parts, wheres, st)}
    end)
  end

  # As count/3, each tile reads only the where's columns and its own.
  defp counts_sql(parts, wheres, st) do
    conditions = Enum.map(wheres, &(&1 && Expr.condition(&1, st)))
    used = List.wrap(parts.where) ++ Enum.reject(conditions, &is_nil/1)

    SQL.join([
      {"SELECT ", []},
      SQL.join(Enum.map(conditions, &count_where/1), ", "),
      from_sql(st.subject, used, st.context),
      where_sql(parts.where)
    ])
  end

  defp count_where(nil), do: {"COUNT(*)", []}

  defp count_where(condition),
    do:
      SQL.join([
        {"COALESCE(SUM(CASE WHEN (", []},
        {condition.sql, condition.params},
        {") THEN 1 ELSE 0 END), 0)", []}
      ])

  @doc """
  The values `expr` takes in the subject's rows, for a filter's `each` (#784). The rows
  are the ones the query's and the each's `where` keep, by their parts that read no picked
  value. It gives `{:ok, {:choices, [{label, value}]}}` for a field that holds a few, such
  as a choice or a list's titles, `{:ok, {:sql, {sql, params}, type}}` for the SQL that
  reads the rest, blanks and all: App.Report.Runner.values/3 leaves them out, or
  `{:ok, {:records, {sql, params}, kind}}` for an activity, such as attendance's, a
  member, or an item: each one's id, its title or name, and an activity's start, in no
  order.
  """
  def values(%Query{} = query, expr, where \\ nil, %Context{} = context) do
    with_subject(query, context, %{}, fn st ->
      e = Expr.compile(expr, st)
      if e.agg, do: fail(Query.line(expr), "Write each with a field, not #{Query.text(expr)}.")
      w = menu_where([query.where, where], st)
      {:ok, each_values(e, w, expr, st)}
    end)
  end

  defp each_values(%{type: type, field: %{choices: choices}}, _w, _expr, st)
       when type in [:choice, :list] and is_function(choices),
       do: {:choices, choices.(st.context)}

  defp each_values(%{type: :bool}, _w, _expr, _st),
    do: {:choices, [{"Yes", "true"}, {"No", "false"}]}

  defp each_values(%{type: type} = e, w, _expr, st)
       when type in [:year, :month, :quarter, :weekday, :hour, :text, :number] do
    {sql, params} = Expr.id_sql(e)

    query =
      SQL.join([
        {["SELECT ", sql], params},
        from_sql(st.subject, Enum.reject([e, w], &is_nil/1), st.context),
        where_sql(w),
        {" GROUP BY 1", []}
      ])

    {:sql, query, type}
  end

  # An activity by its id, labelled by its title. Its start tells apart activities with
  # one title, such as a monthly training, so its menu lists the newest first.
  defp each_values(%{type: {:record, :activity}} = e, w, expr, st) do
    started = e |> started_at(expr) |> Expr.compile(st)

    query =
      SQL.join([
        {["SELECT "], []},
        SQL.join([Expr.id_sql(e), Expr.sort_sql(e), {started.sql, started.params}], ", "),
        from_sql(st.subject, Enum.reject([e, started, w], &is_nil/1), st.context),
        where_sql(w),
        {" GROUP BY 1, 2, 3", []}
      ])

    {:records, query, :activity}
  end

  defp each_values(%{type: {:record, kind}} = e, w, _expr, st) when kind in [:member, :item] do
    query =
      SQL.join([
        {["SELECT "], []},
        SQL.join([Expr.id_sql(e), Expr.sort_sql(e), {"NULL::timestamp", []}], ", "),
        from_sql(st.subject, Enum.reject([e, w], &is_nil/1), st.context),
        where_sql(w),
        {" GROUP BY 1, 2", []}
      ])

    {:records, query, kind}
  end

  defp each_values(_e, _w, expr, _st),
    do:
      fail(
        Query.line(expr),
        "Write each with a field it can list, such as year(started_at), kind, activity, or member.groups."
      )

  # The query's where and the each's narrow its menu, each part joined by and that reads
  # no picked value, as `activity.kind = 'Incident'` does. A part that reads one, as
  # `year(started_at) = :year` or `activity.id = :activity`, only keeps the picked rows.
  defp menu_where(wheres, st) do
    kept =
      wheres
      |> Enum.flat_map(&conjuncts/1)
      |> Enum.filter(&(Expr.condition(&1, st).values == []))

    case kept do
      [] ->
        nil

      [first | rest] ->
        rest |> Enum.reduce(first, &{:op, :and, &2, &1, Query.line(&1)}) |> Expr.condition(st)
    end
  end

  defp conjuncts(nil), do: []
  defp conjuncts({:op, :and, left, right, _line}), do: conjuncts(left) ++ conjuncts(right)
  defp conjuncts(ast), do: [ast]

  @doc """
  The path that reads an activity's, a member's, or an item's id when `expr` names one,
  such as attendance's `activity`: `["activity", "id"]`, or `["id"]` for an activity's
  own title. Nil for anything else, or a mistake, which the query's own check names.
  """
  def id_path(%Query{} = query, {:field, _path, [], _line} = expr, %Context{} = context) do
    case with_subject(query, context, %{}, fn st -> {:ok, Expr.compile(expr, st)} end) do
      {:ok, %{type: {:record, kind}, parents: []}} when kind in @by_id -> ["id"]
      {:ok, %{type: {:record, kind}, parents: [parent]}} when kind in @by_id -> [parent, "id"]
      _other -> nil
    end
  end

  def id_path(_query, _expr, _context), do: nil

  # The start of the activity `expr` names, read through the same parent: attendance's
  # `activity` and `activity.title` both give activity.started_at, never the row's own.
  defp started_at(%{parents: parents}, expr),
    do: {:field, List.insert_at(parents, -1, "started_at"), [], Query.line(expr)}

  defp with_subject(query, context, given, fun) do
    case Catalog.subject(query.from) do
      nil -> {:error, Error.new(query.from_line, unknown_subject(query.from))}
      subject -> fun.(%{subject: subject, context: context, given: given})
    end
  catch
    {:report_error, %Error{} = error} -> {:error, error}
  end

  defp unknown_subject(name) do
    case Expr.closest(name, Catalog.names()) do
      nil -> "There is no subject #{name}. Use one of: #{Enum.join(Catalog.names(), ", ")}."
      close -> "There is no subject #{name}. Did you mean #{close}?"
    end
  end

  defp plan(query, st) do
    parts = parts(query, st)
    check(query, parts)
    {:ok, build(query, with_check_ids(parts, query), st)}
  end

  # A column that opens its row's check needs the check's id, and its item's for the
  # page's address: two hidden columns after the shown ones. A group has no one check.
  defp with_check_ids(parts, query) do
    if not grouped?(query, parts) and Enum.any?(parts.select, &(cell(&1) == :check)),
      do: %{parts | check_ids: Enum.map([:equipment_item_id, :check_id], &own_column/1)},
      else: parts
  end

  defp own_column(name),
    do: %{
      sql: nil |> SQL.table() |> SQL.column(name),
      params: [],
      agg: false,
      parents: [],
      values: [],
      reads: [{nil, name}]
    }

  defp parts(query, st) do
    %{
      select: Enum.map(query.select, &Expr.compile(&1, st)),
      where: query.where && Expr.condition(query.where, st),
      group: Enum.map(query.group_by, &Expr.compile(&1, st)),
      pivot: Enum.map(query.pivot, &Expr.compile(&1, st)),
      order: Enum.map(query.order_by, fn {ast, dir} -> {Expr.compile(ast, st), blanks(dir)} end),
      check_ids: []
    }
  end

  defp blanks(:asc), do: {:asc, :nulls_first}
  defp blanks(:desc), do: {:desc, :nulls_last}
  defp blanks(dir), do: dir

  # Checks

  defp check(query, parts) do
    query.select |> Enum.zip(parts.select) |> Enum.each(&check_shown/1)
    check_where(query.where, parts.where)
    check_pivot(query, parts.select)
    if grouped?(query, parts), do: check_group(query, parts)
    check_limit(query.limit)
    labels(query)
    formats(query, parts)
  end

  defp grouped?(query, parts),
    do: query.group_by != [] or query.pivot != [] or Enum.any?(parts.select, & &1.agg)

  # A report shows values, never a bare condition: `select published = true` is a
  # mistake for `select published`.
  defp check_shown({ast, %{type: :condition}}),
    do:
      fail(Query.line(ast), "Show a field, not a condition: move #{Query.text(ast)} into where.")

  defp check_shown(_shown), do: :ok

  defp check_where(_ast, nil), do: :ok
  defp check_where(_ast, %{agg: false}), do: :ok

  defp check_where(ast, _e),
    do:
      fail(
        Query.line(ast),
        "Take count, sum, avg, min, and max out of where: it picks rows before they are counted."
      )

  defp check_group(query, parts) do
    query.group_by |> Enum.zip(parts.group) |> Enum.each(&check_group_by/1)

    query.select
    |> Enum.zip(parts.select)
    |> ungrouped(query.group_by)
    |> Enum.each(fn ast ->
      text = Query.text(ast)
      fail(Query.line(ast), "Add #{text} to group by, or count it: count(#{text}).")
    end)

    query.order_by
    |> Enum.map(&elem(&1, 0))
    |> Enum.zip(Enum.map(parts.order, &elem(&1, 0)))
    |> ungrouped(query.group_by)
    |> Enum.each(fn ast ->
      fail(Query.line(ast), "Order by a field in group by, or a count, not #{Query.text(ast)}.")
    end)
  end

  # The expressions that are neither counted nor grouped by.
  defp ungrouped(pairs, group_by) do
    for {ast, e} <- pairs, e.agg == false and not grouped_by?(ast, group_by), do: ast
  end

  defp check_group_by({ast, %{agg: false}}), do: ast

  defp check_group_by({ast, _e}),
    do: fail(Query.line(ast), "Group by a field, not #{Query.text(ast)}.")

  # `member.name` is one value for each member, so it shows beside `group by member`.
  defp grouped_by?({:field, [parent, _name], [], _} = ast, group_by),
    do: Enum.any?(group_by, &(Query.same?(&1, ast) or match?({:field, [^parent], [], _}, &1)))

  defp grouped_by?(ast, group_by), do: Enum.any?(group_by, &Query.same?(&1, ast))

  defp check_pivot(%{pivot: []}, _select), do: :ok

  defp check_pivot(%{pivot: [ast | rest]} = query, select) do
    line = Query.line(ast)
    text = Query.text(ast)
    if rest != [], do: fail(line, "Pivot on one field: a report makes columns from one.")

    if match?({:call, name, _, _, _} when name in ["count", "sum", "avg", "min", "max"], ast),
      do: fail(line, "Pivot on a field, not #{text}.")

    unless Enum.any?(select, & &1.agg),
      do: fail(line, "Add a count or sum to select for the pivot to show, such as count(id).")

    if Enum.any?(query.select, &Query.same?(&1, ast)),
      do:
        fail(
          line,
          "Take #{text} out of select: the pivot makes a column for each of its values."
        )
  end

  defp check_limit(n) when is_integer(n) and n > @max_rows,
    do: fail(nil, "Write a limit of #{Format.number(@max_rows)} or fewer.")

  defp check_limit(_n), do: :ok

  defp labels(query) do
    Enum.map(query.labels, fn {ast, text} ->
      unless Enum.any?(query.select, &Query.same?(&1, ast)),
        do: fail(Query.line(ast), "Add #{Query.text(ast)} to select, or take its label out.")

      {Query.strip(ast), text}
    end)
  end

  # Each `format field as name` (#804): a column the select shows, and a format its type has.
  defp formats(query, parts) do
    columns = Enum.zip(query.select, parts.select)
    Enum.map(query.formats, &format(&1, columns))
  end

  defp format({ast, name}, columns) do
    case Enum.find(columns, fn {select, _e} -> Query.same?(select, ast) end) do
      nil -> fail(Query.line(ast), "Add #{Query.text(ast)} to select, or take its format out.")
      {_select, e} -> {Query.strip(ast), checked_format(ast, e, name)}
    end
  end

  defp checked_format(ast, e, name) do
    column = %{type: e.type, cell: cell(e)}

    case {Formats.find(column, name), Formats.all(column)} do
      {nil, []} ->
        fail(Query.line(ast), "Take out the format: #{Query.text(ast)} shows one way.")

      {nil, formats} ->
        names = formats |> Enum.map(&elem(&1, 0)) |> Format.or_list()
        fail(Query.line(ast), "Show #{Query.text(ast)} as #{names}.")

      {found, _formats} ->
        found
    end
  end

  # The plan

  defp build(query, parts, st) do
    pivot? = parts.pivot != []
    used = used(parts)
    {sql, params} = sql(query, parts, st, used)
    labels = labels(query)
    formats = formats(query, parts)

    %Plan{
      subject: st.subject,
      sql: sql,
      params: params,
      columns:
        query.select
        |> Enum.zip(parts.select)
        |> Enum.map(&column(&1, labels, formats, st)),
      values: used |> Enum.flat_map(& &1.values) |> Enum.uniq_by(& &1.name),
      totals: query.totals,
      checks?: parts.check_ids != [],
      noun: if(st.subject.counts_rows? and not grouped?(query, parts), do: noun(st.subject)),
      max_rows: max_rows(query, pivot?, st)
    }
    |> with_pivot(query, parts, st)
  end

  defp noun(%Subject{one: one, many: many}), do: {one, many}

  defp max_rows(_query, _pivot?, %{max_rows: :infinity}), do: nil
  defp max_rows(%{limit: limit}, false, _st) when limit != nil, do: nil
  defp max_rows(_query, _pivot?, %{max_rows: max_rows}), do: max_rows

  # With a pivot, the order and limit wait for the pivot's columns.
  defp sql(query, parts, st, used) do
    pivot? = parts.pivot != []
    where = where_sql(parts.where)

    SQL.join([
      {"SELECT ", []},
      select_list(parts, pivot?),
      from_sql(st.subject, used, st.context),
      where,
      grouped?(query, parts) && group_by(parts),
      order_by(order(query, parts)),
      !pivot? && limit_offset(query, st)
    ])
  end

  defp used(parts) do
    orders = Enum.map(parts.order, &elem(&1, 0))

    List.flatten([
      parts.select,
      List.wrap(parts.where),
      parts.group,
      parts.pivot,
      orders,
      parts.check_ids
    ])
  end

  defp with_pivot(plan, _query, %{pivot: []}, _st), do: plan

  defp with_pivot(plan, query, parts, st) do
    %{
      plan
      | keys: length(parts.group),
        pivot: %{type: hd(parts.pivot).type, choices: choices(hd(parts.pivot), st)},
        order: Enum.map(parts.order, fn {e, dir} -> {combine(e), dir} end),
        limit: query.limit,
        offset: query.offset
    }
  end

  defp column({ast, e}, labels, formats, st) do
    key = Query.strip(ast)
    label = Enum.find_value(labels, e.label, fn {k, text} -> if k == key, do: text end)
    cell = cell(e)
    own = Formats.default(%{type: e.type, cell: cell})
    format = Enum.find_value(formats, own, fn {k, name} -> if k == key, do: name end)

    %{
      label: label,
      type: e.type,
      agg: e.agg,
      total: total(e),
      choices: choices(e, st),
      cell: cell,
      format: format
    }
  end

  # A field's own cell holds for the field itself, not a count or sum of it.
  defp cell(%{agg: agg, field: %{cell: cell}}) when agg in [nil, false], do: cell
  defp cell(_e), do: nil

  # How a total row adds up a column: counts, sums, and plain numbers add up.
  defp total(%{agg: "min", type: type}) when type in [:number, :hours, :km, :money], do: :min
  defp total(%{agg: "max", type: type}) when type in [:number, :hours, :km, :money], do: :max
  defp total(%{agg: "avg"}), do: nil
  defp total(%{type: type}) when type in [:number, :hours, :km, :money], do: :sum
  defp total(_e), do: nil

  defp combine(%{agg: agg}) when agg in ["count", "sum"], do: :sum
  defp combine(%{agg: "min"}), do: :min
  defp combine(%{agg: "max"}), do: :max
  defp combine(%{agg: "avg"}), do: :avg
  defp combine(_e), do: :first

  # A choice shows its label, incident as Incident: `[{label, value}]` in the choices' order.
  defp choices(%{type: :choice, field: %{choices: choices}}, st) when is_function(choices),
    do: choices.(st.context)

  defp choices(_e, _st), do: nil

  # SQL

  defp select_list(parts, pivot?) do
    shown = Enum.with_index(parts.select, fn e, i -> SQL.as(Expr.id_sql(e), "c#{i}") end)
    SQL.join(shown ++ if(pivot?, do: hidden(parts), else: check_ids(parts)), ", ")
  end

  defp check_ids(%{check_ids: ids}),
    do: Enum.with_index(ids, fn e, i -> SQL.as({e.sql, e.params}, "k#{i}") end)

  # With a pivot, the group keys, the pivot, and the order follow the shown columns.
  defp hidden(parts) do
    Enum.concat([
      Enum.with_index(parts.group, fn e, i -> SQL.as(Expr.id_sql(e), "g#{i}") end),
      [SQL.as(Expr.id_sql(hd(parts.pivot)), "p0")],
      Enum.with_index(parts.order, fn {e, _dir}, i -> SQL.as(Expr.sort_sql(e), "o#{i}") end)
    ])
  end

  # The subject's rows and its parents', each with only the columns the expressions read.
  defp from_sql(subject, es, context) do
    parents = es |> Enum.flat_map(& &1.parents) |> Enum.uniq()
    reads = Enum.flat_map(es, & &1.reads)
    fks = Enum.map(parents, &elem(Map.fetch!(subject.parents, &1), 1))
    {sql, params} = source(subject, context, fks ++ columns(reads, nil))
    joins = Enum.map(parents, &parent_join(subject, &1, context, columns(reads, &1)))
    SQL.join([{[" FROM (", sql, ") AS \"s\""], params} | joins])
  end

  defp columns(reads, parent), do: for({^parent, column} <- reads, do: column)

  defp parent_join(subject, parent, context, columns) do
    {subject_name, fk} = Map.fetch!(subject.parents, parent)
    {sql, params} = subject_name |> Catalog.subject() |> source(context, columns)
    table = SQL.table(parent)
    {[" LEFT JOIN (", sql, ") AS ", table, " ON ", table, ".\"id\" = \"s\".\"#{fk}\""], params}
  end

  # The source's columns by name, wrapped so each keeps its name in SQL.
  defp source(%Subject{source: source}, context, columns) do
    {sql, params} =
      case source.(context) do
        {:sql, sql} ->
          sql

        source ->
          query = from(s in subquery(Source.query(source, columns)), select: s)
          SQL.from_query(query, context.repo)
      end

    {sql, params}
  end

  defp where_sql(nil), do: nil
  defp where_sql(where), do: SQL.join([{" WHERE ", []}, {where.sql, where.params}])

  # count(id) with nothing to group by counts every row, with no GROUP BY at all.
  defp group_by(%{group: [], pivot: []}), do: nil

  # What's shown or sorted by beside a group is one value for each (grouped_by?/2), such
  # as `member.name` and a member's own name, but Postgres wants it named here too.
  defp group_by(parts) do
    plain = Enum.reject(parts.select ++ Enum.map(parts.order, &elem(&1, 0)), & &1.agg)

    keys =
      [parts.group, parts.pivot, plain]
      |> Enum.concat()
      |> Enum.flat_map(&[Expr.id_sql(&1), Expr.sort_sql(&1)])
      |> Enum.uniq_by(fn {sql, params} -> {IO.iodata_to_binary(sql), params} end)

    SQL.join([{" GROUP BY ", []}, SQL.join(keys, ", ")])
  end

  # Postgres gives rows in any order without one, so rows a report doesn't sort come by
  # id, and groups by what they group.
  defp order(query, parts) do
    last = if grouped?(query, parts), do: parts.group, else: [own_column(:id)]
    own = if parts.pivot == [], do: parts.order, else: []
    own ++ Enum.map(last, &{&1, {:asc, :nulls_first}})
  end

  defp order_by([]), do: nil

  defp order_by(order) do
    items = Enum.map(order, fn {e, dir} -> SQL.join([Expr.sort_sql(e), {direction(dir), []}]) end)
    SQL.join([{" ORDER BY ", []}, SQL.join(items, ", ")])
  end

  defp direction({:asc, nulls}), do: " ASC" <> nulls(nulls)
  defp direction({:desc, nulls}), do: " DESC" <> nulls(nulls)

  defp nulls(:nulls_first), do: " NULLS FIRST"
  defp nulls(:nulls_last), do: " NULLS LAST"

  # One more row than a report shows, to tell when there are more. A limit of nil is none.
  defp limit_offset(query, st),
    do:
      {" LIMIT ?::bigint OFFSET ?::bigint",
       [query.limit || all_rows(st.max_rows), query.offset || 0]}

  defp all_rows(:infinity), do: nil
  defp all_rows(max_rows), do: max_rows + 1

  defp fail(line, message), do: Expr.fail(line, message)
end
