defmodule App.Report.Expr do
  @moduledoc """
  One expression of a query, checked against App.Report.Catalog and written as SQL.

  An expression is a map: `sql` and `params`; its `type`, a field type
  (App.Report.Field) or `:condition`, `:year`, `:month`, `:quarter`, `:day` (a local
  date), `:weekday` (1 for Monday), `:hour`, or a literal's;
  `agg`, the aggregate it is or holds, or false; for a record, `id`, its id, and `text`,
  the SQL it sorts and compares by; `name` and `label`; the `field` it reads; the
  `parents` and `values` it uses; and `reads`, the source columns it reads as
  `{parent, column}`, with nil for the subject's own. A mistake throws
  `{:report_error, %Error{}}`, which App.Report.Compiler catches.
  """

  alias App.Report.Catalog
  alias App.Report.Context
  alias App.Report.CustomFields
  alias App.Report.Error
  alias App.Report.LocalTime
  alias App.Report.Query
  alias App.Report.Range
  alias App.Report.SQL
  alias App.Report.Value
  alias Service.Like

  @aggregates ~w(count sum avg min max)
  @date_parts ~w(year month quarter days_since date months_since day_of_week hour)
  @numbers [:number, :hours, :km, :money]
  @matches [:contains, :starts_with, :ends_with, :like]
  @texts [:text, :text_literal, :value, :choice, :list]
  @flip %{eq: :eq, ne: :ne, lt: :gt, gt: :lt, le: :ge, ge: :le}

  # Emergency contacts stay out (#827); phone and coordinate have fields by other names.
  @contact ~w(emergency_contact primary_emergency_contact secondary_emergency_contact)
  @renamed %{"phone" => "mobile", "coordinate" => "place"}

  @doc "An expression for `ast`."
  def compile({:field, path, args, line}, st),
    do: field(Enum.map(path, &lower/1), args, line, st)

  def compile({:literal, value, line}, _st), do: literal(value, line)

  def compile({:value, name, line}, _st),
    do: fail(line, "Compare :#{name} with a field, such as year(started_at) = :#{name}.")

  def compile({:range, name, _n, line}, _st),
    do: fail(line, "Compare a date with #{name}, such as started_at = #{name}.")

  def compile({:call, name, distinct?, args, line}, st), do: call(name, distinct?, args, line, st)

  def compile({:not, inner, line}, st) do
    e = condition(inner, st)
    uses(new(["NOT (", e.sql, ")"], e.params, :condition, line), e)
  end

  def compile({:op, op, left, right, line}, st) when op in [:and, :or] do
    l = condition(left, st)
    r = condition(right, st)
    word = if op == :and, do: " AND ", else: " OR "
    uses(new(["(", l.sql, word, r.sql, ")"], l.params ++ r.params, :condition, line), [l, r])
  end

  def compile({:op, op, left, right, line}, st), do: compare(op, left, right, line, st)

  # Arithmetic is a form's (App.Document, #950).
  def compile({:arith, _op, _left, _right, line}, _st),
    do: fail(line, "Take out the arithmetic: a report cannot add, subtract, multiply, or divide.")

  def compile({:is_null, inner, negated?, line}, st), do: null(compile(inner, st), negated?, line)

  def compile({:in, inner, items, negated?, line}, st),
    do: in_list(compile(inner, st), items, negated?, line, st)

  def compile({kind, inner, items, line}, st) when kind in [:includes, :excludes],
    do: includes(kind, compile(inner, st), items, line, st)

  # A custom field's title keeps its case, for messages; the catalog matches it in any.
  defp lower("`" <> _ = title), do: title
  defp lower(name), do: String.downcase(name)

  @doc "An expression that must be a condition, as `where` and `and` take."
  def condition(ast, st) do
    e = compile(ast, st)

    unless e.type in [:condition, :bool],
      do: fail(Query.line(ast), "Write a condition, such as #{example_condition(ast)}.")

    e
  end

  @doc "The SQL that selects and groups an expression: a record's id."
  def id_sql(%{id: {sql, params}}), do: {sql, params}
  def id_sql(e), do: {e.sql, e.params}

  @doc "The SQL that sorts and compares an expression: a record's text."
  def sort_sql(%{text: {sql, params}}), do: {sql, params}
  def sort_sql(e), do: {e.sql, e.params}

  @doc "Throws a mistake on `line`."
  def fail(line, message), do: throw({:report_error, Error.new(line, message)})

  defp example_condition({:field, path, _, _}), do: "#{Enum.join(path, ".")} = 'something'"
  defp example_condition(_ast), do: "published = true"

  defp new(sql, params, type, line, attrs \\ []) do
    Map.merge(
      %{
        sql: sql,
        params: params,
        type: type,
        line: line,
        agg: false,
        id: nil,
        text: nil,
        name: nil,
        label: nil,
        field: nil,
        parents: [],
        values: [],
        reads: []
      },
      Map.new(attrs)
    )
  end

  defp uses(e, others) do
    others = List.wrap(others)

    %{
      e
      | agg: e.agg || Enum.find_value(others, false, & &1.agg),
        parents: Enum.uniq(e.parents ++ Enum.flat_map(others, & &1.parents)),
        values: e.values ++ Enum.flat_map(others, & &1.values),
        reads: Enum.uniq(e.reads ++ Enum.flat_map(others, & &1.reads))
    }
  end

  defp literal(value, line) when is_binary(value),
    do: new(SQL.mark(value), [value], :text_literal, line, value: value)

  defp literal(value, line) when is_number(value),
    do: new(SQL.mark(value), [value], :number_literal, line, value: value)

  defp literal(value, line) when is_boolean(value),
    do: new(SQL.mark(value), [value], :bool_literal, line, value: value)

  defp literal(%Date{}, line),
    do: fail(line, "Compare a date with a date field, such as joined_at > date '2026-01-01'.")

  defp literal(nil, line), do: fail(line, "Write is null, or is not null, to look for a blank.")

  # Fields

  defp field([name], args, line, st), do: subject_field(st.subject, nil, name, args, line, st)

  defp field([parent, name], args, line, st) do
    case Map.fetch(st.subject.parents, parent) do
      {:ok, {subject_name, _fk}} ->
        subject_field(Catalog.subject(subject_name), parent, name, args, line, st)

      :error ->
        fail(line, no_field(st.subject, parent, Map.keys(st.subject.parents), st.context))
    end
  end

  defp field(path, _args, line, _st),
    do:
      fail(line, "Write one dot at most, such as member.name: #{Enum.join(path, ".")} has more.")

  defp subject_field(subject, via, name, args, line, st) do
    field =
      subject
      |> Catalog.field(name, st.context)
      |> known(subject, via, name, line, st.context)

    field
    |> field_expr(subject, via, args, line, st)
    |> Map.put(:name, shown_name(field, via, name))
  end

  # A custom field keeps its title's case in messages.
  defp shown_name(%{custom: custom} = field, via, _name) when custom != nil,
    do: if(via, do: "#{via}.#{field.name}", else: field.name)

  defp shown_name(_field, via, name), do: if(via, do: "#{via}.#{name}", else: name)

  defp known(nil, subject, _via, name, line, _context) when name in @contact,
    do: fail(line, "Reports leave out emergency contacts. #{subject.name} has no field #{name}.")

  defp known(nil, subject, _via, name, line, _context) when is_map_key(@renamed, name),
    do: fail(line, "#{subject.name} has no field #{name}. Use #{@renamed[name]}.")

  defp known(nil, subject, via, name, line, context) do
    others = if via, do: [], else: Map.keys(subject.parents)
    fail(line, no_field(subject, name, others, context))
  end

  defp known(field, _subject, _via, _name, _line, _context), do: field

  defp field_expr(%{custom: custom} = field, subject, via, args, line, st) when custom != nil do
    if args != [], do: fail(line, "#{field.name} takes nothing in brackets. Write #{field.name}.")

    if custom.duplicate?,
      do:
        fail(
          line,
          "Two of #{subject.name}' fields are called #{field.name}. Rename one to report on it."
        )

    {sql, params} = CustomFields.sql(custom, SQL.table(via), st.context)

    new(sql, params, field.type, line,
      label: field.label,
      field: field,
      parents: List.wrap(via),
      reads: [{via, :custom_values}]
    )
  end

  defp field_expr(%{args: [_ | _]} = field, _subject, via, args, line, st),
    do: roll_up(field, via, args, line, st)

  defp field_expr(%{query: query} = field, _subject, via, [], line, st) when query != nil,
    do: roll_up(field, via, [], line, st)

  defp field_expr(%{sql: sql} = field, _subject, via, [], line, st) when sql != nil,
    do: roll_up(field, via, [], line, st)

  defp field_expr(field, _subject, via, [_ | _], line, _st) do
    name = if via, do: "#{via}.#{field.name}", else: field.name
    fail(line, "#{name} takes nothing in brackets. Write #{name}.")
  end

  defp field_expr(%{parent: parent}, _subject, via, _args, line, _st)
       when is_binary(parent) and is_binary(via),
       do:
         fail(
           line,
           "Write #{parent}.name from #{parent}'s own subject: reports reach one record away."
         )

  defp field_expr(%{parent: parent} = field, subject, nil, _args, line, _st)
       when is_binary(parent),
       do: parent_record(subject, field, line)

  defp field_expr(%{id_column: nil} = field, _subject, via, _args, line, _st) do
    sql = via |> SQL.table() |> SQL.column(field.column)

    new(sql, [], field.type, line,
      label: field.label,
      field: field,
      parents: List.wrap(via),
      reads: [{via, field.column}]
    )
  end

  defp field_expr(field, _subject, via, _args, line, _st) do
    table = SQL.table(via)
    id = SQL.column(table, field.id_column)

    new(id, [], field.type, line,
      id: {id, []},
      text: {SQL.column(table, field.column), []},
      label: field.label,
      field: field,
      parents: List.wrap(via),
      reads: [{via, field.id_column}, {via, field.column}]
    )
  end

  # A parent, such as attendance's member: its id, and the text its own subject shows.
  defp parent_record(subject, field, line) do
    {subject_name, fk} = Map.fetch!(subject.parents, field.parent)
    shown = subject_name |> Catalog.subject() |> Map.fetch!(:fields) |> Enum.find(& &1.id_column)
    table = SQL.table(field.parent)
    id = SQL.column(table, :id)

    new(id, [], field.type, line,
      id: {id, []},
      text: {SQL.column(table, shown.column), []},
      label: field.label,
      field: field,
      parents: [field.parent],
      reads: [{nil, fk}, {field.parent, :id}, {field.parent, shown.column}]
    )
  end

  defp roll_up(field, via, args, line, st) do
    if length(args) != length(field.args),
      do: fail(line, "Write #{example(field)}: #{takes(field)}.")

    {args, values} =
      field.args
      |> Enum.zip(args)
      |> Enum.map(fn {kind, arg} -> arg(kind, arg, field, line, st) end)
      |> Enum.unzip()

    table = SQL.table(via)
    {sql, params} = field_sql(field, table, args, st.context)

    new(sql, params, field.type, line,
      field: field,
      label: field.label,
      parents: List.wrap(via),
      values: Enum.reject(values, &is_nil/1),
      reads: [{via, :id}]
    )
  end

  # A rule's query of ids, as a true-or-false field.
  defp field_sql(%{query: query}, table, args, context) when query != nil do
    {sql, params} = context |> query.(args) |> SQL.from_query(context.repo)
    {["(", table, ".\"id\" IN (", sql, "))"], params}
  end

  defp field_sql(field, table, args, context), do: field.sql.(table, args, context)

  @doc "A field as written with example arguments, such as `not_seen(365)`."
  def example(%{args: []} = field), do: field.name

  def example(field),
    do: "#{field.name}(#{Enum.map_join(field.args, ", ", &arg_example/1)})"

  defp arg_example(:days), do: "365"
  defp arg_example(:period), do: "'2026'"
  defp arg_example(:tag), do: "'all'"
  defp arg_example(:group), do: "'Callout'"

  defp takes(field), do: "it takes " <> Enum.map_join(field.args, " and ", &arg_text/1)

  defp arg_text(:days), do: "a number of days"
  defp arg_text(:period), do: "a period: 'all', a year, or '90d'"
  defp arg_text(:tag), do: "a tag's title, or 'all'"
  defp arg_text(:group), do: "a group's title, or 'all'"

  defp arg(:days, {:literal, n, _}, _field, _line, _st) when is_integer(n) and n > 0, do: {n, nil}

  defp arg(:days, _arg, field, line, _st),
    do: fail(line, "Write #{example(field)}: it takes a whole number of days.")

  defp arg(:period, {:literal, text, _}, field, line, _st) when is_binary(text) do
    if Service.Period.valid?(text),
      do: {text, nil},
      else: fail(line, "Write #{example(field)}: a period is 'all', a year, or '90d'.")
  end

  defp arg(:tag, {:literal, text, _}, _field, _line, _st) when is_binary(text), do: {text, nil}

  # A group by its title; picked, by its id, as Members' Group filter links (#784).
  defp arg(:group, {:literal, text, _}, field, line, st) when is_binary(text) do
    lower = String.downcase(text)
    titled? = fn {title, _id} -> String.downcase(title) == lower end

    case :group |> arg_choices(st.context, nil) |> Enum.find(titled?) do
      {_title, id} -> {id, nil}
      nil -> fail(line, "Write #{example(field)}: there is no group '#{text}'.")
    end
  end

  defp arg(kind, {:value, name, _}, _field, _line, st) when kind in [:period, :tag, :group] do
    given = Map.get(st.given, name)
    choices = arg_choices(kind, st.context, given)
    picked = Value.pick(:choice, given, choices, st.context.today)

    {picked,
     %Value{name: name, label: Value.label(name), kind: :choice, choices: choices, value: picked}}
  end

  defp arg(_kind, _arg, field, line, _st),
    do: fail(line, "Write #{example(field)}: #{takes(field)}.")

  # A picked period or tag's menu: All first. A period keeps a year its link names
  # with no activity in it, as a milestone's year can be (#1187).
  defp arg_choices(:period, context, given) do
    years = if Service.Period.kind(given) == :year, do: [String.to_integer(given)], else: []
    [{"All", "all"} | Service.Period.rolling_kinds()] ++ year_choices(context, years)
  end

  defp arg_choices(:tag, context, _given),
    do: [{"All", "all"} | Catalog.tag_titles(context)]

  defp arg_choices(:group, %Context{groups: groups}, _given),
    do: [{"All", "all"} | for({title, id} <- groups, do: {title, "#{id}"})]

  defp no_field(subject, name, others, context) do
    names = subject |> Catalog.shown_fields(context) |> Enum.map(& &1.name) |> Enum.concat(others)

    case closest(name, names) do
      nil -> "#{subject.name} has no field #{name}. Its fields are listed beside the query."
      close -> "#{subject.name} has no field #{name}. Did you mean #{close}?"
    end
  end

  @doc "The name in `names` closest to `name`, or nil when none is close."
  def closest(name, names) do
    lower = String.downcase(name)

    names
    |> Enum.map(&{&1, String.jaro_distance(lower, String.downcase(&1))})
    |> Enum.filter(fn {_name, score} -> score >= 0.75 end)
    |> Enum.max_by(&elem(&1, 1), fn -> {nil, 0} end)
    |> elem(0)
  end

  # Functions

  defp call(name, distinct?, args, line, st) when name in @aggregates do
    if distinct? and name != "count",
      do: fail(line, "Write distinct only in count, such as count(distinct member).")

    arg =
      one_arg(args, line, "#{name} takes one field, such as #{name}(#{example_arg(name)}).", st)

    if arg.agg, do: fail(line, "Write one of count, sum, avg, min, or max at a time.")
    uses(aggregate(name, distinct?, arg, line), arg)
  end

  defp call(name, false, args, line, st) when name in @date_parts do
    arg = one_arg(args, line, "#{name} takes one date, such as #{name}(started_at).", st)

    unless arg.type == :date and arg.params == [],
      do: fail(line, "#{name} takes a date field, such as #{name}(started_at).")

    uses(
      date_part(name, LocalTime.local(arg.sql, st.context.timezone), arg, line, st.context),
      arg
    )
  end

  defp call(name, false, args, line, st) when name in ["lower", "upper"] do
    arg = one_arg(args, line, "#{name} takes one text field, such as #{name}(title).", st)
    {sql, params} = sort_sql(arg)
    uses(new([String.upcase(name), "(", sql, ")"], params, :text, line, label: arg.label), arg)
  end

  # A number from text, as BCSARA's "How many people received assistance from SAR?" is
  # text: blank when it holds none, so "N/A" isn't counted as 0.
  defp call("number", false, args, line, st) do
    arg = one_arg(args, line, "number takes one text field, such as number(`People helped`).", st)

    unless arg.type == :text,
      do: fail(line, "number reads a number from text. #{arg.name} is #{type_text(arg.type)}.")

    params = Enum.concat([arg.params, arg.params, arg.params])
    uses(new(CustomFields.number_sql(arg.sql), params, :number, line, label: arg.label), arg)
  end

  # Only the digits, so PROS#2025-123456 and 2025-123456 are one file number (#363).
  defp call("digits", false, args, line, st) do
    arg =
      one_arg(
        args,
        line,
        "digits takes one text field, such as digits(`Agency file number`).",
        st
      )

    unless arg.type == :text,
      do: fail(line, "digits keeps the digits of text. #{arg.name} is #{type_text(arg.type)}.")

    sql = ["NULLIF(regexp_replace(", arg.sql, ", '[^0-9]', '', 'g'), '')"]
    uses(new(sql, arg.params, :text, line, label: arg.label), arg)
  end

  defp call(name, true, _args, line, _st),
    do:
      fail(
        line,
        "Write distinct only in count, such as count(distinct member). #{name} cannot take it."
      )

  defp one_arg([arg], _line, _message, st), do: compile(arg, st)
  defp one_arg(_args, line, message, _st), do: fail(line, message)

  defp example_arg("count"), do: "id"
  defp example_arg(_name), do: "hours"

  defp aggregate("count", distinct?, arg, line) do
    {sql, params} = id_sql(arg)
    inner = if distinct?, do: ["DISTINCT ", sql], else: sql
    new(["COUNT(", inner, ")"], params, :number, line, agg: "count", label: "Count")
  end

  # The sum of a condition counts the rows it holds for (#826), such as
  # sum(joined_at = THIS_YEAR) beside count(id), a stat's second number.
  defp aggregate("sum", _distinct?, %{type: :condition} = arg, line),
    do:
      new(["SUM(CASE WHEN ", arg.sql, " THEN 1 ELSE 0 END)"], arg.params, :number, line,
        agg: "sum",
        label: "Count"
      )

  defp aggregate(name, _distinct?, %{type: type} = arg, line)
       when name in ["sum", "avg"] and type in [:bool | @numbers] do
    sql = if type == :bool, do: ["(", arg.sql, ")::integer"], else: arg.sql
    type = if type == :bool, do: :number, else: type
    label = if name == "sum", do: arg.label, else: "Average #{String.downcase(arg.label)}"
    new([String.upcase(name), "(", sql, ")"], arg.params, type, line, agg: name, label: label)
  end

  defp aggregate(name, _distinct?, %{type: type} = arg, line)
       when name in ["min", "max"] and
              type in [:date, :text, :year, :month, :day, :weekday, :hour | @numbers] do
    new([String.upcase(name), "(", arg.sql, ")"], arg.params, type, line,
      agg: name,
      label: min_max_label(name, type, arg.label)
    )
  end

  defp aggregate(name, _distinct?, arg, line),
    do: fail(line, "#{name} adds up numbers and hours. #{arg.name} is #{type_text(arg.type)}.")

  # `time` is the column's local time.
  defp date_part("year", time, arg, line, _context),
    do: new(extract("YEAR", time), [], :year, line, label: "Year", date: arg)

  defp date_part("month", time, _arg, line, _context),
    do: new(extract("MONTH", time), [], :month, line, label: "Month")

  defp date_part("quarter", time, _arg, line, _context),
    do: new(extract("QUARTER", time), [], :quarter, line, label: "Quarter")

  defp date_part("days_since", time, arg, line, context) do
    new(["(?::date - ", time, "::date)"], [context.dates_today], :number, line,
      label: "Days since #{String.downcase(arg.label)}"
    )
  end

  # The local date, a calendar's day (#826).
  defp date_part("date", time, arg, line, _context),
    do: new([time, "::date"], [], :day, line, label: arg.label)

  # Whole months from the date's month to this one, 0 for this month (#826), so
  # `months_since(started_at) < 12` is this month and the 11 before it.
  defp date_part("months_since", time, arg, line, context) do
    new(
      ["(?::integer - (", extract("YEAR", time), " * 12 + ", extract("MONTH", time), "))"],
      [context.dates_today.year * 12 + context.dates_today.month],
      :number,
      line,
      label: "Months since #{String.downcase(arg.label)}"
    )
  end

  # 1 for Monday to 7 for Sunday, a week grid's rows (#826).
  defp date_part("day_of_week", time, _arg, line, _context),
    do: new(extract("ISODOW", time), [], :weekday, line, label: "Day")

  # The local hour, 0 to 23 (#826).
  defp date_part("hour", time, _arg, line, _context),
    do: new(extract("HOUR", time), [], :hour, line, label: "Hour")

  defp extract(part, time), do: ["EXTRACT(", part, " FROM ", time, ")::integer"]

  defp min_max_label("min", :date, label), do: "First #{String.downcase(label)}"
  defp min_max_label("max", :date, label), do: "Last #{String.downcase(label)}"
  defp min_max_label("min", _type, label), do: "Lowest #{String.downcase(label)}"
  defp min_max_label("max", _type, label), do: "Highest #{String.downcase(label)}"

  defp type_text(type) when type in [:text, :choice], do: "text"
  defp type_text(:list), do: "a list"
  defp type_text(:date), do: "a date"
  defp type_text(type) when type in [:number, :hours, :km, :money], do: "a number"
  defp type_text({:record, kind}) when kind in [:activity, :item], do: "an #{kind}"
  defp type_text({:record, kind}), do: "a #{kind}"
  defp type_text(_type), do: "not a number"

  # Comparisons

  defp compare(op, {:value, _, _} = left, right, line, st)
       when is_map_key(@flip, op) and elem(right, 0) != :value,
       do: compare(Map.fetch!(@flip, op), right, left, line, st)

  defp compare(op, {:literal, _, _} = left, {:field, _, _, _} = right, line, st)
       when is_map_key(@flip, op),
       do: compare(Map.fetch!(@flip, op), right, left, line, st)

  defp compare(op, left, right, line, st) do
    l = compile(left, st)
    if l.type == :condition, do: fail(line, "Write and or or between conditions.")

    if l.type == :place,
      do: fail(line, "Compare #{l.name} only with is null or is not null.")

    if l.type == :photo,
      do: fail(line, "Use has_photo to compare: #{l.name} only shows the photo.")

    compare_right(op, l, right, line, st)
  end

  defp compare_right(op, l, {:range, name, n, _}, line, st) when is_map_key(@flip, op) do
    unless l.type == :date,
      do: fail(line, "Compare #{name} with a date field, such as started_at = #{name}.")

    dates(op, l, Range.of(name, n, st.context), line)
  end

  defp compare_right(op, l, {:literal, %Date{} = date, _}, line, st) when is_map_key(@flip, op) do
    unless l.type == :date,
      do: fail(line, "Compare a date with a date field, such as joined_at > date '2026-01-01'.")

    dates(op, l, Range.day(date, st.context), line)
  end

  defp compare_right(_op, _l, {:literal, nil, _}, line, _st),
    do: fail(line, "Write is null, or is not null, to look for a blank.")

  defp compare_right(op, l, {:value, name, _}, line, st), do: compare_value(op, l, name, line, st)

  defp compare_right(op, l, right, line, st) when op in @matches,
    do: match(op, l, compile(right, st), line)

  defp compare_right(op, l, right, line, st),
    do: compare_sides(op, l, compile(right, st), line, st)

  # A value matched with contains, such as the search box's :q, is text whatever it
  # meets: compared with tags, it would otherwise be a menu of their titles.
  defp compare_value(op, l, name, line, st) when op in @matches do
    given = Map.get(st.given, name)
    value = %Value{name: name, label: Value.label(name), kind: :text, value: given || ""}
    r = new("?::text", [value.value], :value, line, value: value.value)
    %{match(op, l, r, line) | values: [value | l.values]}
  end

  # A date compared with `=` is a period (#1137): its rows in the days picked, worked out
  # on the query's own day.
  defp compare_value(:eq, %{type: :date} = l, name, line, st) do
    value = period_value(name, st)
    bounds = Service.Period.bounds(value.value, st.context.timezone, st.context.dates_now)
    e = dates(:eq, l, bounds, line)
    %{e | values: [value | e.values]}
  end

  defp compare_value(op, l, name, line, st) do
    value = value(name, l, st)
    param = value_param(value, l)
    r = new(SQL.mark(param), [param], :value, line, value: value.value)
    e = value_compare(value.kind, op, l, r, value, line, st)
    %{e | values: [value | e.values]}
  end

  defp value_compare(:date, op, l, _r, value, line, st) when is_map_key(@flip, op),
    do: dates(op, l, Range.day(value.value, st.context), line)

  defp value_compare(:date, _op, _l, _r, value, line, _st),
    do: fail(line, "Compare :#{value.name} with =, <, or >.")

  defp value_compare(_kind, op, l, r, _value, line, st), do: compare_sides(op, l, r, line, st)

  # A year compared with one is a range of its date, compared as stored (#784): no row's
  # local year to work out, and `year(started_at) = 2025` reads as `started_at` in 2025.
  defp compare_sides(op, %{date: date}, %{value: year}, line, st)
       when is_integer(year) and year in 1900..2199 and is_map_key(@flip, op),
       do: dates(op, date, Range.year(year, st.context), line)

  defp compare_sides(op, l, r, line, st) do
    {left_sql, left_params} = compared_sql(l)
    {right_sql, right_params} = right_param(l, r, line, st)
    fold? = text_like?(l) and r.type in @texts

    # Postgres refuses to compare text with a number, so unlike sides compare as text.
    {left_sql, right_sql} =
      if family(l) == family(r),
        do: {left_sql, right_sql},
        else: {as_text(left_sql), as_text(right_sql)}

    sql = [fold(left_sql, fold?), " ", op_sql(op), " ", fold(right_sql, fold?)]
    uses(new(sql, left_params ++ right_params, :condition, line), [l, r])
  end

  defp as_text(sql), do: ["(", sql, ")::text"]

  # A picked value is written as its left side's type (value_param/2).
  defp family(%{type: :value, value: value}) when is_number(value), do: :number
  defp family(%{type: :value, value: value}) when is_boolean(value), do: :bool
  defp family(%{type: :value, value: value}) when is_binary(value), do: :text
  defp family(%{type: type}) when type in [:date, :day], do: type
  defp family(%{type: type}) when type in [:bool, :bool_literal], do: :bool
  defp family(%{type: :number_literal}), do: :number

  defp family(%{type: type}) when type in [:year, :month, :quarter, :weekday, :hour | @numbers],
    do: :number

  defp family(_text), do: :text

  # The right side in the left side's terms: a choice by its label or value, and hours as
  # minutes.
  defp right_param(%{type: :choice} = l, %{type: :text_literal, value: text}, line, st),
    do: {"?::text", [choice_value(l, text, line, st)]}

  defp right_param(%{type: :hours}, %{type: :number_literal, value: n}, _line, _st),
    do: {"?::numeric", [n * 60]}

  defp right_param(%{type: type} = l, %{type: :text_literal}, line, _st)
       when type in [:year, :month, :quarter, :weekday, :hour, :bool, :date | @numbers],
       do: fail(line, "Compare #{l.name || "it"} with #{example_value(type)}, not text.")

  defp right_param(%{type: :list} = l, _r, line, _st),
    do:
      fail(
        line,
        "Use includes or excludes with #{l.name}, such as #{l.name} includes ('Callout')."
      )

  defp right_param(_l, r, _line, _st), do: {r.sql, r.params}

  defp example_value(:bool), do: "true or false"
  defp example_value(:date), do: "a date, such as date '2026-01-01'"
  defp example_value(_type), do: "a number"

  defp choice_value(l, text, line, st) do
    choices = l.field.choices.(st.context)
    lower = String.downcase(text)

    found =
      Enum.find(choices, fn {label, value} ->
        lower in [String.downcase(label), String.downcase(value)]
      end)

    case found do
      {_label, value} -> value
      nil -> fail(line, "#{l.name} is never '#{text}'. Use one of: #{choice_list(choices)}.")
    end
  end

  defp choice_list(choices), do: Enum.map_join(choices, ", ", &"'#{elem(&1, 0)}'")

  defp match(op, l, r, line) do
    unless text_like?(l) or l.type in [:choice, :list],
      do: fail(line, "Use #{op_sql(op)} with a text field, such as title contains 'river'.")

    unless r.type in [:text_literal, :value],
      do: fail(line, "Write text in quotes after #{op_sql(op)}, such as '#{op_example(op)}'.")

    {sql, params} = compared_sql(l)
    {match_sql, match_params} = list_match(l.type, op, sql, Map.get(r, :value) || "")
    uses(new(match_sql, params ++ match_params, :condition, line), [l, r])
  end

  # A list matches when one of its titles does, so a search can look in tags (#784).
  defp list_match(:list, op, sql, value) do
    {inner, params} = match_sql(op, "value", value)

    {[
       "EXISTS (SELECT 1 FROM jsonb_array_elements_text(",
       sql,
       ") AS t(value) WHERE ",
       inner,
       ")"
     ], params}
  end

  defp list_match(_type, op, sql, value), do: match_sql(op, sql, value)

  defp match_sql(:contains, sql, value),
    do: {["strpos(", Like.fold_sql(sql), ", ", Like.fold_sql("?::text"), ") > 0"], [value]}

  defp match_sql(:like, sql, value), do: like_sql(sql, Like.wildcards(value))
  defp match_sql(:starts_with, sql, value), do: like_sql(sql, Like.escape(value) <> "%")
  defp match_sql(:ends_with, sql, value), do: like_sql(sql, "%" <> Like.escape(value))

  defp like_sql(sql, pattern),
    do: {[Like.fold_sql(sql), " LIKE ", Like.fold_sql("?::text"), " ESCAPE '\\'"], [pattern]}

  defp op_example(:like), do: "%river%"
  defp op_example(_op), do: "river"

  defp op_sql(:eq), do: "="
  defp op_sql(:ne), do: "!="
  defp op_sql(:lt), do: "<"
  defp op_sql(:gt), do: ">"
  defp op_sql(:le), do: "<="
  defp op_sql(:ge), do: ">="
  defp op_sql(:contains), do: "contains"
  defp op_sql(:starts_with), do: "starts with"
  defp op_sql(:ends_with), do: "ends with"
  defp op_sql(:like), do: "like"

  defp text_like?(%{type: type}), do: type == :text or match?({:record, _}, type)

  # Both sides are lowered in SQL, as Elixir also lowers É.
  defp fold(sql, true), do: ["lower(", sql, ")"]
  defp fold(sql, false), do: sql

  # A record compares by its text, such as a member by name.
  defp compared_sql(%{type: {:record, _}} = e), do: sort_sql(e)
  defp compared_sql(e), do: {e.sql, e.params}

  defp null(e, negated?, line) do
    {sql, params} = id_sql(e)
    {sql, params} = null_sql(e.type, negated?, sql, params)
    uses(new(sql, params, :condition, line), e)
  end

  # An empty list is a blank too.
  defp null_sql(:list, true, sql, params),
    do: {["(", sql, " IS NOT NULL AND jsonb_array_length(", sql, ") > 0)"], params ++ params}

  defp null_sql(:list, false, sql, params),
    do: {["(", sql, " IS NULL OR jsonb_array_length(", sql, ") = 0)"], params ++ params}

  defp null_sql(_type, true, sql, params), do: {[sql, " IS NOT NULL"], params}
  defp null_sql(_type, false, sql, params), do: {[sql, " IS NULL"], params}

  defp in_list(e, items, negated?, line, st) do
    {sql, params} = compared_sql(e)
    {item_params, values} = items(items, e, st)
    like? = Enum.all?(item_params, &(family(%{type: :value, value: &1}) == family(e)))
    sql = if like?, do: sql, else: as_text(sql)
    item_params = if like?, do: item_params, else: Enum.map(item_params, &to_string/1)
    fold? = text_like?(e)
    in_sql = [fold(sql, fold?), " IN (", marks(item_params, fold?), ")"]
    sql = [if(negated?, do: "NOT (", else: "("), in_sql, ")"]
    params = params ++ item_params
    uses(new(sql, params, :condition, line, values: values), e)
  end

  defp includes(kind, %{type: :list} = e, items, line, st) do
    {item_params, values} = items(items, e, st)
    item_params = Enum.map(item_params, &to_string/1)
    word = if kind == :includes, do: "EXISTS", else: "NOT EXISTS"

    sql = [
      word,
      " (SELECT 1 FROM jsonb_array_elements_text(",
      e.sql,
      ") AS t(value) WHERE lower(value) IN (",
      marks(item_params, true),
      "))"
    ]

    uses(new(sql, e.params ++ item_params, :condition, line, values: values), e)
  end

  defp includes(kind, e, _items, line, _st),
    do:
      fail(
        line,
        "Use #{kind} with a list field, such as groups or tags. For #{e.name}, write in (...)."
      )

  defp marks(params, fold?),
    do: Enum.map_intersperse(params, ", ", &fold(SQL.mark(&1), fold? and is_binary(&1)))

  defp items(items, e, st) do
    {params, values} = items |> Enum.map(&item(&1, e, st)) |> Enum.unzip()
    {params, Enum.concat(values)}
  end

  defp item({:literal, text, line}, %{type: :choice} = e, st) when is_binary(text),
    do: {choice_value(e, text, line, st), []}

  defp item({:literal, value, _line}, _e, _st) when is_binary(value) or is_number(value),
    do: {value, []}

  defp item({:value, name, _line}, e, st) do
    value = value(name, e, st)
    {value_param(value, e), [value]}
  end

  defp item(other, _e, _st),
    do: fail(Query.line(other), "Write each item as text in quotes, such as ('Callout', 'Rope').")

  # A date range compared with `op`: `=` is inside it, `<` before it, `>` after it.
  defp dates(op, l, {start, finish}, line) do
    {sql, params} = date_sql(op, l.sql, l.params, start, finish)
    uses(new(sql, params, :condition, line), l)
  end

  defp date_sql(:eq, sql, p, start, finish),
    do:
      {["(", sql, " >= ?::timestamp AND ", sql, " < ?::timestamp)"],
       Enum.concat([p, [start], p, [finish]])}

  defp date_sql(:ne, sql, p, start, finish),
    do:
      {["(", sql, " < ?::timestamp OR ", sql, " >= ?::timestamp)"],
       Enum.concat([p, [start], p, [finish]])}

  defp date_sql(:lt, sql, p, start, _finish),
    do: {[sql, " < ?::timestamp"], Enum.concat(p, [start])}

  defp date_sql(:ge, sql, p, start, _finish),
    do: {[sql, " >= ?::timestamp"], Enum.concat(p, [start])}

  defp date_sql(:gt, sql, p, _start, finish),
    do: {[sql, " >= ?::timestamp"], Enum.concat(p, [finish])}

  defp date_sql(:le, sql, p, _start, finish),
    do: {[sql, " < ?::timestamp"], Enum.concat(p, [finish])}

  # Values

  defp value(name, l, st) do
    {kind, choices} = value_kind(l, st.context)
    picked = Value.pick(kind, Map.get(st.given, name), choices, st.context.today)
    %Value{name: name, label: Value.label(name), kind: kind, choices: choices, value: picked}
  end

  defp period_value(name, %{context: context} = st) do
    picked = Value.pick(:period, Map.get(st.given, name), [], context.today)

    choices =
      Service.Period.report_menu(picked, context.years, [picked], context.now, context.timezone)

    %Value{name: name, label: Value.label(name), kind: :period, choices: choices, value: picked}
  end

  defp value_kind(%{type: :year}, context), do: {:year, year_choices(context)}
  defp value_kind(%{type: :date}, _context), do: {:date, []}
  defp value_kind(%{type: :bool}, _context), do: {:choice, [{"Yes", "true"}, {"No", "false"}]}

  defp value_kind(%{type: type}, _context)
       when type in [:month, :quarter, :weekday, :hour | @numbers],
       do: {:number, []}

  defp value_kind(%{type: type, field: field}, context) when type in [:choice, :list],
    do: {:choice, field.choices.(context)}

  defp value_kind(_e, _context), do: {:text, []}

  defp value_param(%Value{kind: :choice, choices: [{"Yes", "true"}, _]} = value, _l),
    do: value.value == "true"

  defp value_param(%Value{value: value}, %{type: :hours}) when is_number(value), do: value * 60
  defp value_param(%Value{value: value}, _l), do: value

  # The years with activities, newest first, and this year.
  defp year_choices(%Context{today: today, years: years}, extra \\ []) do
    [today.year | years ++ extra]
    |> Enum.uniq()
    |> Enum.sort(:desc)
    |> Enum.map(&{Integer.to_string(&1), Integer.to_string(&1)})
  end
end
