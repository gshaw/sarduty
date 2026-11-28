defmodule Web.TeamSwitchConfirmTest do
  # The confirms before a team admin notice (#1128), with 0, 1, 3, and 4 recipients, and
  # turning off ID cards at 2, 6, and 12 (/styles/confirm-dialog#many).
  use ExUnit.Case, async: true

  alias App.Model.Organization
  alias App.Model.Team
  alias Web.TeamSwitchConfirm

  @team %Team{name: "Coast Range SAR"}
  @wsara %Organization{short_name: "WSARA", name: "Western SAR Association"}

  @alex [%{name: "Alex Chen", email: "alex@example.com"}]
  @three @alex ++
           [
             %{name: "Avery Chen", email: "avery@example.com"},
             %{name: "Sam Lee", email: "sam@example.com"}
           ]
  @four [
    %{name: "Alex Chen", email: "alex@example.com"},
    %{name: "Avery Chen", email: "avery@example.com"},
    %{name: "Sam Lee", email: "sam@example.com"},
    %{name: "Zoe Park", email: "zoe@example.com"}
  ]

  test "the line names 1 to 3 for a SAR Duty admin, else counts, and says when nobody gets one" do
    assert TeamSwitchConfirm.recipients_line(@alex, true) ==
             "Emails Alex Chen, its team admin who uses SAR Duty."

    assert TeamSwitchConfirm.recipients_line(@three, true) ==
             "Emails Alex Chen, Avery Chen, and Sam Lee, its team admins who use SAR Duty."

    assert TeamSwitchConfirm.recipients_line(@four, true) ==
             "Emails 4 team admins who use SAR Duty."

    assert TeamSwitchConfirm.recipients_line([], true) ==
             "Nobody gets an email: none of its team admins has logged in to SAR Duty yet."
  end

  test "an organization admin sees a count, never names" do
    assert TeamSwitchConfirm.recipients_line(@alex, false) ==
             "Emails 1 team admin who uses SAR Duty."

    assert TeamSwitchConfirm.recipients_line(@three, false) ==
             "Emails 3 team admins who use SAR Duty."
  end

  test "Turn on ID cards asks, with its own button" do
    assert TeamSwitchConfirm.id_cards_on(@team, @alex, true) == %{
             "data-confirm" =>
               "Turn on ID cards for Coast Range SAR? Members add their card from Your membership. Emails Alex Chen, its team admin who uses SAR Duty.",
             "data-confirm-button" => "Turn on ID cards"
           }
  end

  test "Turn off ID cards counts the ID cards, and from 10 waits on a box" do
    assert TeamSwitchConfirm.id_cards_off(@team, 2, @four, true) == %{
             "data-confirm" =>
               "Turn off ID cards for Coast Range SAR? This cancels its 2 ID cards. Emails 4 team admins who use SAR Duty."
           }

    six = TeamSwitchConfirm.id_cards_off(@team, 6, [], true)
    refute Map.has_key?(six, "data-confirm-check")

    assert TeamSwitchConfirm.id_cards_off(@team, 12, [], true)["data-confirm-check"] ==
             "I understand 12 ID cards stop working."
  end

  test "Remove a team" do
    assert TeamSwitchConfirm.remove_team(@team, @wsara, @alex, true) == %{
             "data-confirm" =>
               "Remove Coast Range SAR from WSARA? Emails Alex Chen, its team admin who uses SAR Duty."
           }
  end

  test "Add a team names the hours tags only when the organization sets one" do
    assert TeamSwitchConfirm.add_team(@team, %{@wsara | primary_hours_tag: "WSARA"}, [], true) ==
             {"Add Coast Range SAR to WSARA?",
              "Its ID cards name Western SAR Association, and its tax credit letters count WSARA's hours tags. Nobody gets an email: none of its team admins has logged in to SAR Duty yet."}

    assert TeamSwitchConfirm.add_team(@team, @wsara, @alex, true) ==
             {"Add Coast Range SAR to WSARA?",
              "Its ID cards name Western SAR Association. Emails Alex Chen, its team admin who uses SAR Duty."}
  end
end
