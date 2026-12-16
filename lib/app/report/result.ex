defmodule App.Report.Result do
  @moduledoc """
  A report's rows, as App.Report.Runner reads them back.

  - `columns`: `%{label, type, choices, total, pivot, cell, format}`: `pivot` is the pivot
    value a column shows, or nil, and `pivot_type` its type; `cell` is the field's own cell
    (App.Report.Field), and `format` how it draws (App.Report.Formats), nil for one way
  - `rows`: a list of values per row, in the columns' order. A record is its id; a date
    a `DateTime`; hours are minutes; a list is its titles.
  - `totals`: the total row, nil without `totals`; a column that does not add up is nil
  - `more?`: whether rows past the most a report shows were left out
  - `checks`: with a column that opens its row's check (App.Report.Field's `cell:
    :check`), each row's `{item_id, check_id}`, in the rows' order; `[]` otherwise
  - `noun`: the rows' own words, `{"check", "checks"}`, or nil to count by the first column
  - `values`: the values picked to run it (App.Report.Value)
  """

  defstruct columns: [],
            rows: [],
            totals: nil,
            more?: false,
            checks: [],
            noun: nil,
            values: [],
            subject: nil
end
