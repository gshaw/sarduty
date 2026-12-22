defmodule App.Operation.GetMembershipLetterTest do
  use App.DataCase

  import App.DataFixtures

  alias App.AccountsFixtures
  alias App.Document
  alias App.Model.MembershipLetter
  alias App.Model.PublishedPDF
  alias App.Model.Team
  alias App.Operation.GetMembershipLetter
  alias App.Operation.ReadDocument
  alias App.Report.Context

  # The wording's own worked examples are the expect lines in
  # priv/documents/membership_letter.txt.

  @now ~U[2026-12-20 20:50:00.000000Z]

  setup do
    team =
      %{legal_name: "Coast Range Search and Rescue Society", membership_letters_enabled: true}
      |> team_fixture()
      |> signer_fixture()
      |> set(member_logins: true)

    %{
      team: team,
      member: member_fixture(team, %{name: "Cameron Ruiz"}),
      user: AccountsFixtures.user_fixture()
    }
  end

  defp set(record, changes), do: record |> Ecto.Changeset.change(changes) |> Repo.update!()

  test "publishes a letter for the member's day", %{team: team, member: member, user: user} do
    assert {:ok, letter} = GetMembershipLetter.call(team, member, :member, user, @now)

    assert letter.name == "Membership letter"
    assert letter.title == "Membership letter Coast Range Search and Rescue Society"
    assert letter.filename == "Membership_letter_Coast_Range_Search_and_Rescue_Society.pdf"
    assert letter.subject == "member:#{member.id}:2026-12-20"
    assert {letter.member_id, letter.year, letter.user_id} == {member.id, nil, user.id}
    # The verify page's Published on is the day the letter prints.
    assert letter.inserted_at == @now

    assert letter.shows == [
             %{"label" => "Name", "text" => "Cameron Ruiz"},
             %{"label" => "Member as of", "text" => "December 20, 2026"}
           ]

    assert "%PDF" <> _ = PublishedPDF.attachment(letter).content
  end

  test "the same day gets the same letter, and the next day in the team's time zone another",
       %{team: team, member: member, user: user} do
    {:ok, first} = GetMembershipLetter.call(team, member, :member, user, @now)
    bytes = PublishedPDF.attachment(first).content

    member = set(member, name: "Cameron Lee")
    no_signer = set(team, authorized_by_name: nil)

    # December 21 in UTC, still December 20 in Vancouver.
    evening = ~U[2026-12-21 05:00:00.000000Z]
    {:ok, again} = GetMembershipLetter.call(no_signer, member, :team_admin, user, evening)
    assert again.id == first.id
    assert PublishedPDF.attachment(again).content == bytes

    team = signer_fixture(no_signer)

    {:ok, next} =
      GetMembershipLetter.call(team, member, :member, user, ~U[2026-12-21 08:30:00.000000Z])

    assert next.id != first.id
    assert next.subject == "member:#{member.id}:2026-12-21"

    assert [:current, :current] ==
             Enum.map([first, next], &(PublishedPDF |> Repo.get!(&1.id) |> PublishedPDF.status()))
  end

  test "a missing signer's title publishes nothing and says who can fix it",
       %{team: team, member: member, user: user} do
    team = set(team, authorized_by_title: nil)
    problem = "This letter cannot be published without the signer's title."

    assert GetMembershipLetter.call(team, member, :member, user, @now) ==
             {:error, "#{problem} Ask a team admin to add what is missing."}

    assert GetMembershipLetter.call(team, member, :team_admin, user, @now) ==
             {:error, "#{problem} Add what is missing in team settings."}

    assert Repo.aggregate(PublishedPDF, :count) == 0
    assert [%{name: "team.signer_title"}] = GetMembershipLetter.missing_settings(team, @now)
  end

  test "what the team still needs is read with no logo loaded", %{team: team} do
    team = team_logo_fixture(team, png_fixture(100, 100))
    text = Document.read("membership_letter")
    needs_logo = String.replace(text, "\nneeds ", "\nneeds team.logo, ")

    {:ok, read} = ReadDocument.settings(text, Context.new(team, @now))
    refute read.values["team.logo"]

    {:ok, read} = ReadDocument.settings(needs_logo, Context.new(team, @now))
    assert read.values["team.logo"]
    assert ReadDocument.needed(read.doc, read.values, read.read) == []
  end

  test "someone who may not have one gets no letter, even one from earlier that day",
       %{team: team, member: member, user: user} do
    {:ok, _letter} = GetMembershipLetter.call(team, member, :member, user, @now)
    off = set(team, membership_letters_enabled: false)

    assert GetMembershipLetter.call(off, member, :member, user, @now) ==
             {:error, "Your team has membership letters turned off."}

    no_cards = set(team, id_cards_enabled: false)

    assert GetMembershipLetter.call(no_cards, member, :team_admin, user, @now) ==
             {:error, "ID cards are off. Email support@sarduty.com to ask."}

    retired = set(member, left_at: ~U[2026-12-01 20:00:00Z])

    assert GetMembershipLetter.call(team, retired, :team_admin, user, @now) ==
             {:error, "Only a current member can get a membership letter."}
  end

  describe "MembershipLetter.refusal/3" do
    @on %Team{id_cards_enabled: true, member_logins: true, membership_letters_enabled: true}

    test "a current member, away or not, may get one" do
      for standing <- [:active, {:away, %{}}],
          who <- [:member, :team_admin],
          do: assert(MembershipLetter.refusal(@on, standing, who) == nil)
    end

    test "nobody gets one for someone who isn't a current member, or with ID cards off" do
      for standing <- [:retired, :retiring, :not_a_person],
          who <- [:member, :team_admin],
          do: assert(MembershipLetter.refusal(@on, standing, who) == :not_current)

      off = %{@on | id_cards_enabled: false}
      assert MembershipLetter.refusal(off, :active, :member) == :letters_off
      assert MembershipLetter.refusal(off, :active, :team_admin) == :id_cards_off
    end

    test "the switch and member logins stop the member, never a team admin" do
      for key <- [:member_logins, :membership_letters_enabled] do
        off = Map.put(@on, key, false)
        assert MembershipLetter.refusal(off, :active, :member) == :letters_off
        assert MembershipLetter.refusal(off, :active, :team_admin) == nil
      end
    end
  end
end
