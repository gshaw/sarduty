defmodule Rel.EnvShTest do
  # cspell:ignore AFLAGS fdaa
  use ExUnit.Case, async: true

  @script Path.expand("../../rel/env.sh.eex", __DIR__)

  @cluster_vars ~w(ERL_AFLAGS ECTO_IPV6 DNS_CLUSTER_QUERY RELEASE_DISTRIBUTION RELEASE_NODE ELIXIR_ERL_OPTIONS)

  @fly %{
    "FLY_APP_NAME" => "sarduty",
    "FLY_IMAGE_REF" => "registry.fly.io/sarduty:deployment-01ABC",
    "FLY_PRIVATE_IP" => "fdaa:0:1::3"
  }

  @ipv4_cluster %{
    "DNS_CLUSTER_QUERY" => "app.example.internal",
    "NODE_IP" => "10.0.1.5",
    "RELEASE_COOKIE" => "x",
    "RELEASE_COMMAND" => "start"
  }

  @no_cookie "SAR Duty: clustering needs RELEASE_COOKIE, the same secret on every server.\n"
  @half "SAR Duty: set both DNS_CLUSTER_QUERY and NODE_IP to cluster, or neither to run as one node.\n"

  defp source(vars) do
    clear = for {name, _value} <- System.get_env(), name != "PATH", do: {name, nil}
    err_path = Path.join(System.tmp_dir!(), "env_sh_#{System.unique_integer([:positive])}")

    {out, status} =
      System.cmd("sh", ["-c", ~s(. "$1" 2>"$2"; env), "sh", @script, err_path],
        env: clear ++ Map.to_list(vars)
      )

    err = File.read!(err_path)
    File.rm!(err_path)

    case status do
      0 -> {:ok, parse(out)}
      _ -> {:error, status, out, err}
    end
  end

  defp parse(out) do
    for line <- String.split(out, "\n", trim: true),
        [name, value] <- [String.split(line, "=", parts: 2)],
        into: %{},
        do: {name, value}
  end

  defp assert_one_node(vars) do
    assert {:ok, env} = source(vars)
    for name <- @cluster_vars, do: refute(Map.has_key?(env, name), name)
  end

  test "DW1: on Fly, today's five values and nothing else" do
    expected = %{
      "ERL_AFLAGS" => "-proto_dist inet6_tcp",
      "ECTO_IPV6" => "true",
      "DNS_CLUSTER_QUERY" => "sarduty.internal",
      "RELEASE_DISTRIBUTION" => "name",
      "RELEASE_NODE" => "sarduty-01ABC@fdaa:0:1::3"
    }

    for vars <- [
          @fly,
          Map.merge(@fly, %{"NODE_IP" => "10.0.1.5", "DNS_CLUSTER_QUERY" => "other"})
        ] do
      assert {:ok, env} = source(vars)
      assert Map.take(env, Map.keys(expected)) == expected
      refute Map.has_key?(env, "ELIXIR_ERL_OPTIONS")
      refute Map.has_key?(env, "RELEASE_COOKIE")
    end

    assert {:ok, %{"RELEASE_COOKIE" => "x"}} = source(Map.put(@fly, "RELEASE_COOKIE", "x"))
  end

  test "DW2: one node with nothing set, or only half of Fly's variables" do
    assert_one_node(%{})
    assert_one_node(%{"FLY_APP_NAME" => "sarduty"})
  end

  test "DW3: empty is unset" do
    assert_one_node(%{"DNS_CLUSTER_QUERY" => "", "NODE_IP" => "", "FLY_PRIVATE_IP" => ""})
  end

  test "DW4: a cluster on IPv4" do
    assert {:ok, env} = source(@ipv4_cluster)
    assert env["RELEASE_DISTRIBUTION"] == "name"
    assert env["RELEASE_NODE"] == "sarduty@10.0.1.5"
    assert env["DNS_CLUSTER_QUERY"] == "app.example.internal"

    assert env["ELIXIR_ERL_OPTIONS"] ==
             "-kernel inet_dist_listen_min 9100 inet_dist_listen_max 9100"

    refute Map.has_key?(env, "ERL_AFLAGS")

    assert {:ok, rpc} = source(%{@ipv4_cluster | "RELEASE_COMMAND" => "rpc"})
    refute Map.has_key?(rpc, "ELIXIR_ERL_OPTIONS")
    assert Map.take(rpc, @cluster_vars) == Map.take(env, @cluster_vars -- ["ELIXIR_ERL_OPTIONS"])
  end

  test "DW5: a cluster on IPv6" do
    assert {:ok, env} = source(%{@ipv4_cluster | "NODE_IP" => "fd00::5"})
    assert env["RELEASE_NODE"] == "sarduty@fd00::5"
    assert env["ERL_AFLAGS"] == "-proto_dist inet6_tcp"
  end

  test "DW6: a cluster without a cookie stops" do
    assert source(Map.delete(@ipv4_cluster, "RELEASE_COOKIE")) == {:error, 1, "", @no_cookie}
    assert source(%{@ipv4_cluster | "RELEASE_COOKIE" => ""}) == {:error, 1, "", @no_cookie}
  end

  test "DW7: one cluster setting without the other stops" do
    assert source(%{"DNS_CLUSTER_QUERY" => "app.example.internal"}) == {:error, 1, "", @half}
    assert source(%{"NODE_IP" => "10.0.1.5"}) == {:error, 1, "", @half}
  end
end
