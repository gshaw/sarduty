defmodule App.Report.ReportWordsFuzzTest do
  # The built-in reports with whole words, values, and lines swapped, so nearly every input
  # parses and the fuzzer's coverage lands on the compiler and the SQL. Each runs as a
  # report and as its page on Coast Range SAR (App.SampleRepo).
  # `mix test` replays the seeds and saved failures. To fuzz: mise run fuzz
  use ExUnit.Case, async: true
  use ExFuzz

  import ExUnit.CaptureLog

  alias App.Report
  alias App.Report.BuiltIn
  alias App.Report.Context
  alias App.Report.Error
  alias App.ReportWords

  # Runner's message for SQL that Postgres refused: the compiler wrote it wrong.
  @bad_sql "This report could not run. Try again, or change its query."

  # A seed per built-in report, unchanged: the first byte picks it.
  @tag timeout: 5_000
  fuzz "built-in reports with words swapped run or give a report error",
       data <- binary(),
       seeds: Enum.map(0..(length(BuiltIn.all()) - 1), &<<&1>>) do
    text = ReportWords.query(data)
    context = Context.new(App.SampleRepo.team(), App.SampleRepo.now(), repo: App.SampleRepo)

    {run, log} = with_log(fn -> Report.run_sample(text) end)
    check!(run, log, text)

    {page, log} = with_log(fn -> Report.page_in(context, text) end)
    check!(page, log, text)
  end

  defp check!({:ok, _result}, _log, _text), do: :ok

  defp check!({:error, %Error{message: @bad_sql}}, log, text),
    do: flunk("The compiler wrote SQL that Postgres refused.\nquery:\n#{text}\n#{log}")

  defp check!({:error, %Error{}}, _log, _text), do: :ok
end
