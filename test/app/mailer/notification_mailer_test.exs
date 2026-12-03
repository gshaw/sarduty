defmodule App.Mailer.NotificationMailerTest do
  use ExUnit.Case, async: true

  alias App.Mailer.NotificationMailer
  alias App.Model.Member
  alias App.Model.Team

  @team %Team{id: 1, name: "Coast Range SAR", subdomain: "coastrange"}
  @reader %Member{id: 9, name: "Alex Chen", email: "alex@example.com"}

  defp items(n) do
    [
      %{name: "Sam Rivera", date: ~D[2026-11-29]},
      %{name: "Riley Okafor", date: ~D[2026-11-30]},
      %{name: "Riley Okafor", date: ~D[2026-11-29]}
    ]
    |> Enum.take(n)
  end

  test "3 chores: subject, lines A to Z, both links" do
    email = NotificationMailer.build(@team, :chores, @reader, items(3))
    base = Web.Endpoint.url() <> "/teams/coastrange"

    assert email.subject == "Coast Range SAR: 3 chores to accept"
    assert email.to == [{"Alex Chen", "alex@example.com"}]
    assert email.from == {"SAR Duty", "noreply@sarduty.com"}
    assert email.reply_to == {"", "support@sarduty.com"}

    assert email.text_body == """
           Members logged 3 chores since yesterday morning. They wait for a team admin.

           - Riley Okafor, Nov 29, 2026
           - Riley Okafor, Nov 30, 2026
           - Sam Rivera, Nov 29, 2026

           Accept or decline them on the Dashboard:
           #{base}

           You get this email because of Coast Range SAR's team settings, under Notifications:
           #{base}/settings/notifications
           """
  end

  test "1 chore reads in the singular" do
    email = NotificationMailer.build(@team, :chores, @reader, items(1))

    assert email.subject == "Coast Range SAR: 1 chore to accept"

    assert email.text_body =~
             "Members logged 1 chore since yesterday morning. It waits for a team admin."

    assert email.text_body =~ "Accept or decline it on the Dashboard:"
  end

  test "certificates, for 1 and for 3" do
    one = NotificationMailer.build(@team, :certificates, @reader, items(1))
    assert one.subject == "Coast Range SAR: 1 certificate to accept"
    assert one.text_body =~ "Members sent 1 certificate since yesterday morning. It waits"

    three = NotificationMailer.build(@team, :certificates, @reader, items(3))
    assert three.subject == "Coast Range SAR: 3 certificates to accept"

    assert three.text_body =~
             "Members sent 3 certificates since yesterday morning. They wait for a team admin."
  end

  test "names members and days only, never what they did or sent" do
    for kind <- [:chores, :certificates] do
      body = NotificationMailer.build(@team, kind, @reader, items(3)).text_body
      lines = body |> String.split("\n") |> Enum.filter(&String.starts_with?(&1, "- "))
      assert Enum.all?(lines, &Regex.match?(~r/^- [A-Za-z ]+, [A-Z][a-z]{2} \d+, \d{4}$/, &1))
    end
  end
end
