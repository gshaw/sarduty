defmodule App.Ops.ProdGuardTest do
  # The hook in .claude/settings.json that keeps agents on bin/prod (docs/production.md).
  use ExUnit.Case, async: true

  @hook Path.expand("../../../.claude/hooks/prod-guard", __DIR__)

  # The decision for one Bash command, as Claude Code would get it: "allow" when silent.
  defp decision(command), do: command |> hook() |> Map.get("permissionDecision", "allow")

  # The question shown with an "ask".
  defp reason(command), do: hook(command)["permissionDecisionReason"]

  defp hook(command) do
    script = ~s(printf '%s' "$1" | jq -Rs '{tool_input: {command: .}}' | "$2")
    env = for {name, _value} <- System.get_env(), name != "PATH", do: {name, nil}
    {out, 0} = System.cmd("sh", ["-c", script, "sh", command, @hook], env: env)

    case out do
      "" -> %{}
      json -> Jason.decode!(json)["hookSpecificOutput"]
    end
  end

  test "refuses raw fly ssh, fly console, machine exec, and the ssh token" do
    for command <- [
          ~s|FLY_ACCESS_TOKEN=$(fnox get FLY_SARDUTY_SSH_TOKEN) fly ssh console -a sarduty -C "x"|,
          "timeout 90 flyctl ssh console -a sarduty",
          "cd x && fly ssh sftp shell",
          "fly console -a sarduty",
          "fly machines exec 123 ls",
          "x=$(fnox get FLY_SARDUTY_SSH_TOKEN | wc -c)"
        ] do
      assert decision(command) == "deny", command
    end
  end

  test "refuses sarduty-ops's own ways into production" do
    for command <- [
          ~s|bin/rpc sarduty production 'IO.puts(1)'|,
          "cd ~/Developer/sarduty-ops && bin/psql sarduty production",
          "timeout 90 /Users/someone/sarduty-ops/bin/psql sarduty production --write",
          "bin/exec sarduty production ls",
          "~/Developer/sarduty-ops/bin/exec sarduty production ls /app",
          "bin/exec sarduty-records production sh -c 'cat >/tmp/x' <x",
          "bin/kamal sarduty production app exec --reuse bash",
          "bin/server sarduty-1 docker ps",
          "aws --profile sarduty ssm start-session --target i-1"
        ] do
      assert decision(command) == "deny", command
    end
  end

  test "refuses reading the deploy key" do
    for command <- [
          "fnox get AWS_SARDUTY_DEPLOY_ACCESS_KEY_ID",
          "fnox get AWS_SARDUTY_DEPLOY_SECRET_ACCESS_KEY | wc -c",
          "AWS_SECRET_ACCESS_KEY=$(fnox get AWS_SARDUTY_DEPLOY_SECRET_ACCESS_KEY) aws s3 ls",
          "lib/deploy-key",
          "cd ~/Developer/sarduty-ops && lib/deploy-key | jq .",
          "key=$(~/Developer/sarduty-ops/lib/deploy-key)",
          "timeout 9 sh lib/deploy-key",
          "grep -q 'x' docs/a.md && lib/deploy-key",
          ~s|grep "$(lib/deploy-key)" docs|,
          ~s|grep "x$" docs/a.md; lib/deploy-key; echo "y"|
        ] do
      assert decision(command) == "deny", command
    end
  end

  test "keeps agents off bin/prod console, and asks before fix" do
    assert decision("bin/prod console --why x") == "deny"
    assert decision("/Users/someone/sarduty/bin/prod console --why x") == "deny"
    assert decision("bin/prod fix make-admin a@example.org --why x") == "ask"
  end

  test "asks in plain words, naming the task and why" do
    assert reason(~s|bin/prod fix make-admin a@example.org --why "#517 test"|) ==
             "Run make-admin in production? It changes data. Why: #517 test"

    assert reason(
             "bin/prod fix restore-team deleted_team_15_20261217000000 --why='mistaken delete'"
           ) ==
             "Run restore-team in production? It changes data. Why: mistaken delete"
  end

  test "lets reads, deploys, logs, and text that only mentions them through" do
    for command <- [
          ~s|bin/prod query "select 1" --why "#517"|,
          "bin/prod list",
          ~s|grep -rn "fly ssh" docs|,
          ~s|git commit -m "bin/prod fix make-admin"|,
          "mise run deploy",
          "bin/rpc sarduty trial 'IO.puts(1)'",
          "bin/psql sarduty trial",
          "bin/exec sarduty trial ls /app",
          "fnox get CLOUDFLARE_API_TOKEN",
          ~s(grep -rnE "bin/exec sarduty production|lib/deploy-key" docs),
          ~s|grep -rn "fnox get AWS_SARDUTY_DEPLOY_ACCESS_KEY_ID" docs|,
          "grep -rnE '(bin/exec sarduty production ls|bin/rpc)' docs",
          ~s{grep -rnE "(fnox get AWS_SARDUTY_DEPLOY_ACCESS_KEY_ID|fly)" docs},
          "rg -n 'bin/exec|lib/deploy-key|bin/server' docs",
          ~s{grep -rnE "(bin/exec sarduty production ls|lib/deploy-key)$" docs},
          ~S{grep -rn -A 3 "\"x$\|(lib/deploy-key)" docs},
          "grep -n fnox lib/deploy-key",
          "cat lib/deploy-key",
          "cat bin/server lib/database.sh",
          "bin/kamal sarduty production app logs",
          "fly logs -a sarduty --no-tail"
        ] do
      assert decision(command) == "allow", command
    end
  end
end
