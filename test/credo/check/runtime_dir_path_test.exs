unless Code.ensure_loaded?(Credo.Check.RuntimeDirPath),
  do: Code.require_file("credo/check/runtime_dir_path.ex")

defmodule Credo.Check.RuntimeDirPathTest do
  use Credo.Test.Case

  alias Credo.Check.RuntimeDirPath

  setup_all do
    {:ok, _apps} = Application.ensure_all_started(:credo)
    :ok
  end

  test "#931's shape: a __DIR__ path in an attribute, read inside a function" do
    """
    defmodule App.Operation.CheckTypst do
      @sample_mark_path Path.expand("../../../priv/pdf/sample-mark.png", __DIR__)
      @external_resource @sample_mark_path

      defp files, do: %{"mark.png" => File.read!(@sample_mark_path)}
    end
    """
    |> to_source_file("lib/module.ex")
    |> run_check(RuntimeDirPath)
    |> assert_issue(fn issue -> assert issue.trigger == "@sample_mark_path" end)
  end

  test "__DIR__ inside a function" do
    """
    defmodule App.Letters do
      def template, do: File.read!(Path.join(__DIR__, "letter.typ"))
    end
    """
    |> to_source_file("lib/module.ex")
    |> run_check(RuntimeDirPath)
    |> assert_issue(fn issue -> assert issue.trigger == "__DIR__" end)
  end

  test "a file embedded at compile time, in the module body, passes" do
    """
    defmodule Web.TermsLive do
      @path Path.expand("../../../TERMS.md", __DIR__)
      @external_resource @path
      @terms File.read!(@path)

      def terms, do: @terms
    end
    """
    |> to_source_file("lib/module.ex")
    |> run_check(RuntimeDirPath)
    |> refute_issues()
  end

  test "a path from Application.app_dir/2 passes" do
    """
    defmodule App.Operation.CheckTypst do
      defp mark, do: :sarduty |> Application.app_dir("priv/pdf/sample-mark.png") |> File.read!()
    end
    """
    |> to_source_file("lib/module.ex")
    |> run_check(RuntimeDirPath)
    |> refute_issues()
  end

  test "a test may read its own files from __DIR__" do
    """
    defmodule App.Ops.ProdGuardTest do
      defp hook, do: Path.expand("../../../.claude/hooks/prod-guard", __DIR__)
    end
    """
    |> to_source_file("test/app/ops/prod_guard_test.exs")
    |> run_check(RuntimeDirPath)
    |> refute_issues()
  end
end
