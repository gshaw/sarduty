defmodule App.Operation.CheckFileTest do
  use ExUnit.Case, async: true

  alias App.Operation.CheckFile

  @clean "NO_THREATS_FOUND"

  describe "verdict/2" do
    test "clean once every variant is clean" do
      assert CheckFile.verdict([@clean, @clean, @clean], 5) == :clean
      assert CheckFile.verdict([@clean, @clean, nil], 5) == :waiting
    end

    test "a virus in any one fails it, answered or not" do
      assert CheckFile.verdict([@clean, "THREATS_FOUND", nil], 5) == :virus
      assert CheckFile.verdict(["UNSUPPORTED", "THREATS_FOUND"], 5) == :virus
    end

    test "a variant the check can't read, and a broken check" do
      assert CheckFile.verdict([@clean, "UNSUPPORTED"], 5) == :unreadable
      assert CheckFile.verdict([@clean, "ACCESS_DENIED"], 5) == :broken
      assert CheckFile.verdict(["FAILED", nil], 5) == :broken
    end

    test "waits ten minutes, and gives up after an hour" do
      assert CheckFile.verdict([nil], 600) == :waiting
      assert CheckFile.verdict([nil], 3599) == :waiting
      assert CheckFile.verdict([@clean, nil], 3600) == :no_answer
    end
  end
end
