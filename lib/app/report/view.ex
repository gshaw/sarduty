defmodule App.Report.View do
  @moduledoc """
  A report run as a page (#784): its rows, and the controls its page's clauses draw.

  - `result`: the rows shown (App.Report.Result)
  - `total`: how many rows there are across pages
  - `page`: an `App.Page` when the report has `page`, or nil
  - `search?`: whether it has a search box, and `q` what it searches for
  - `switch`: nil, or `%{name, label, picked, tiles}`, each tile `%{value, label, count}`
    with All first unless it's `required`
  - `filters`: `%{name, label, picked, default, more, options, combobox, dates}`,
    `options` as `[{label, value}]` with All first unless it's `required`, `combobox`
    true for a menu of activities, and `dates` a period's picked dates as `{first,
    last}` (#1137), or nil
  - `sorts`: by column index, the header's `[{arrow, sort}]`, the first what a click on it
    picks; `sort` is the rows' sort
  - `values`: the query's other `:name` values (App.Report.Value), each a menu of its own
  - `params`: the picks as the URL writes them, and `defaults`, what each control starts
    on, so a URL leaves them out; `picks` holds them all, defaults too, for
    App.Report.start_on/2
  - `period`: the first and last day of the report's one period, as `{first, last}`
    (#1137), or nil
  - `chart`: what the query's `chart` draws from every row (App.Report.Chart.build/4),
    or nil
  """

  defstruct [
    :result,
    :page,
    :sort,
    :chart,
    :period,
    total: 0,
    search?: false,
    q: "",
    switch: nil,
    filters: [],
    sorts: %{},
    values: [],
    params: %{},
    picks: %{},
    defaults: %{}
  ]
end
