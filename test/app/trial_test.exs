defmodule App.TrialTest do
  use ExUnit.Case, async: true

  alias App.Trial

  test "nothing but the trial's files and Mapbox gets out" do
    for url <- [
          "https://api.team-manager.ca.d4h.com/v3/whoami",
          "https://records.sarduty.com/v3/whoami",
          "https://api.twilio.com/2010-04-01/Accounts/x/Messages.json",
          "https://api.cloudflare.com/client/v4/accounts/x/email/sending/send",
          "https://api.push.apple.com/3/device/x",
          "https://walletobjects.googleapis.com/walletobjects/v1/genericObject",
          "https://api.anthropic.com/v1/messages",
          "https://hc-ping.com/x",
          "https://sarduty-files.s3.ca-west-1.amazonaws.com/x",
          "https://api.mapbox.com.example.org/",
          "http://api.mapbox.com/"
        ],
        method <- [:get, :post] do
      assert {:error, %Req.TransportError{reason: :blocked_in_trial}} =
               Req.request(method: method, url: url, adapter: Trial)
    end
  end

  test "no schedule, sync, or refresh runs" do
    config =
      :sarduty
      |> Application.fetch_env!(Oban)
      |> Keyword.merge(queues: [default: 5, sync: 1, refresh: 1], cron: [crontab: [x: 1]])

    trial = Trial.oban(config)
    assert trial[:queues] == [default: 5]
    refute trial[:cron]
  end
end
