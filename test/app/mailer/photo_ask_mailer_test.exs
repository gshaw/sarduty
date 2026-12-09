defmodule App.Mailer.PhotoAskMailerTest do
  use ExUnit.Case, async: true

  alias App.Mailer.PhotoAskMailer

  @member %{name: "Cameron Ruiz"}
  @team %{name: "Coast Range SAR", id_cards_enabled: true}
  @url "https://sarduty.test/photos/token"

  defp second(clean_up?) do
    @member
    |> then(&PhotoAskMailer.paragraphs(:ask, &1, @team, nil, nil, @url, clean_up?))
    |> Enum.at(1)
  end

  # The email that asks for a photo (#1030). While Clean up is available (#1031) any
  # background works, and the email says so.
  test "with Clean up off the email says nothing about the background" do
    assert second(false) ==
             "Coast Range SAR needs a new photo for your ID card. Take one with your phone: it takes a minute."
  end

  test "while Clean up is available any background works" do
    assert second(true) ==
             "Coast Range SAR needs a new photo for your ID card. Take one with your phone: it takes a minute, and any background works."
  end

  test "a team with ID cards off is promised no card" do
    team = %{name: "Coast Range SAR", id_cards_enabled: false}

    assert PhotoAskMailer.subject_line(:ask, team) == "Coast Range SAR needs a photo of you"

    assert PhotoAskMailer.subject_line(:declined, team) ==
             "Coast Range SAR needs another photo of you"

    for kind <- [:ask, :declined] do
      paragraphs = PhotoAskMailer.paragraphs(kind, @member, team, nil, nil, @url, false)
      refute Enum.any?(paragraphs, &(is_binary(&1) and &1 =~ "ID card"))
    end

    second = fn kind ->
      kind |> PhotoAskMailer.paragraphs(@member, team, nil, nil, @url, false) |> Enum.at(1)
    end

    assert second.(:ask) ==
             "Coast Range SAR needs a new photo of you. Take one with your phone: it takes a minute."

    assert second.(:declined) ==
             "A team admin checked the photo you added for Coast Range SAR, and needs another one."
  end

  test "the rest of the email is the same either way" do
    asker = %{name: "Alex Chen", email: "alex@example.com"}
    off = PhotoAskMailer.paragraphs(:ask, @member, @team, asker, "Sunglasses.", @url, false)
    on = PhotoAskMailer.paragraphs(:ask, @member, @team, asker, "Sunglasses.", @url, true)

    assert List.delete_at(off, 1) == List.delete_at(on, 1)
    assert {:button, "Add a photo", @url} in on
  end

  # A decline asks for another (#1028): who checked it, their words, and the link.
  test "the ask a decline made says the photo was declined, with the message" do
    asker = %{name: "Alex Chen", email: "alex@example.com"}

    assert PhotoAskMailer.paragraphs(
             :declined,
             @member,
             @team,
             asker,
             "Try facing a window.",
             @url,
             false
           ) ==
             [
               "Hi Cameron Ruiz,",
               "Alex Chen checked the photo you added for your Coast Range SAR ID card, and needs another one.",
               "Alex Chen: “Try facing a window.”",
               {:button, "Add another photo", @url},
               "It takes a minute, with your phone, and needs no login.",
               "Coast Range SAR, through SAR Duty"
             ]

    assert PhotoAskMailer.subject_line(:declined, @team) ==
             "Coast Range SAR needs another photo for your ID card"

    refute PhotoAskMailer.paragraphs(:declined, @member, @team, nil, nil, @url, false)
           |> Enum.any?(&(is_binary(&1) and &1 =~ "“"))
  end
end
