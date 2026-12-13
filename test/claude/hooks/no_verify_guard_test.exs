defmodule Claude.Hooks.NoVerifyGuardTest do
  # The hook in .claude/settings.json that refuses a commit skipping the pre-commit hook.
  use ExUnit.Case, async: true

  @hook Path.expand("../../../.claude/hooks/no-verify-guard", __DIR__)

  # The decision for one Bash command, as Claude Code would get it: "allow" when silent.
  defp decision(command) do
    script = ~s(printf '%s' "$1" | jq -Rs '{tool_input: {command: .}}' | "$2")
    env = for {name, _value} <- System.get_env(), name != "PATH", do: {name, nil}
    {out, 0} = System.cmd("sh", ["-c", script, "sh", command, @hook], env: env)

    case out do
      "" -> "allow"
      json -> Jason.decode!(json)["hookSpecificOutput"]["permissionDecision"]
    end
  end

  test "refuses --no-verify and commit's -n" do
    for command <- [
          ~s|git commit --no-verify -m "Fix"|,
          ~s|git commit -m "Fix" -n|,
          ~s|git commit -anm "Fix"|,
          ~s|cd x && git -C . commit -n|,
          "git push --no-verify",
          ~s|git commit -F msg.txt --no-verify|,
          "git commit -n; git push",
          "git commit -an&& git push"
        ] do
      assert decision(command) == "deny", command
    end
  end

  test "lets commits, a message that names the flags, and push's dry run through" do
    for command <- [
          ~s|git commit -m "Fix"|,
          ~s|git commit -am "Never use --no-verify or -n"|,
          "git commit -F msg.txt",
          "git commit -m \"$(cat <<'EOF'\nNo --no-verify here\nEOF\n)\"",
          "git push -n origin HEAD",
          ~s|grep -rn "no-verify" AGENTS.md|,
          "git log --grep=--no-verify",
          "git log -S --no-verify --oneline"
        ] do
      assert decision(command) == "allow", command
    end
  end
end
