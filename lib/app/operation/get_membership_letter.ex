defmodule App.Operation.GetMembershipLetter do
  @moduledoc """
  A member's membership letter for today (#1260), for the member on Your membership or a
  team admin on the member's page. The first request of the team's day publishes it, and
  the rest get the same PDF, whatever changed since. Who may get one is checked every
  time (App.Model.MembershipLetter.refusal/3). Printing happens before the write, since
  Typst takes a while and an open transaction holds its rows from everyone else.
  """

  alias App.Accounts.User
  alias App.Document
  alias App.Model.DemoTeam
  alias App.Model.Member
  alias App.Model.MembershipLetter
  alias App.Model.PublishedPDF
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Operation.PrintDocument
  alias App.Operation.ReadDocument
  alias App.Report.Context

  @document "membership_letter"

  @doc "`{:ok, letter}`, or `{:error, message}` for `who`, `:member` or `:team_admin`."
  def call(
        %Team{id: team_id} = team,
        %Member{team_id: team_id} = member,
        who,
        %User{} = user,
        now
      ) do
    subject = MembershipLetter.subject(member.id, Service.Period.today(now, team.timezone))

    case MembershipLetter.refusal(team, Standing.today(member, team, now), who) do
      nil -> todays(team, subject) || publish(team, member, subject, who, user, now)
      refusal -> {:error, refusal_text(refusal)}
    end
  end

  defp todays(team, subject) do
    case PublishedPDF.get_current(team.id, MembershipLetter.name(), subject) do
      nil -> nil
      letter -> {:ok, letter}
    end
  end

  defp publish(team, member, subject, who, user, now) do
    {:ok, read} =
      @document
      |> Document.read()
      |> ReadDocument.call(Context.new(team, now), %{member: member.id})

    case ReadDocument.needed(read.doc, read.values, read.read) do
      [] ->
        code = PublishedPDF.generate_code()

        attrs = %{
          team_id: team.id,
          name: MembershipLetter.name(),
          subject: subject,
          code: code,
          member_id: member.id,
          user_id: user.id,
          inserted_at: now
        }

        # Stale is another request that published today's while this one printed.
        case PublishedPDF.publish(attrs, print(team, read, code), nil) do
          {:ok, letter} -> {:ok, letter}
          {:error, :stale} -> todays(team, subject)
        end

      needed ->
        {:error, "#{ReadDocument.needed_error("This letter", needed)} #{fix_text(who)}"}
    end
  end

  defp print(team, %{doc: doc, values: values}, code) do
    link = PublishedPDF.verify_link(code)
    output = Document.evaluate(doc, Map.put(values, "pdf.verify_link", link), team.timezone)
    mark = if DemoTeam.demo?(team), do: :sample
    {:ok, pdf} = PrintDocument.call(output, mark: mark, verify: link)

    %{
      attachment: %{
        content: pdf,
        title: output.title,
        filename: Service.StringHelpers.to_filename("#{output.title}.pdf")
      },
      shows: output.shows
    }
  end

  @doc """
  The team's settings a letter needs that are blank, as ReadDocument.needed/3 lists them:
  the Features tab's banner. `[]` when letters can be published.
  """
  def missing_settings(%Team{} = team, now) do
    {:ok, %{doc: doc, values: values, read: read}} =
      @document |> Document.read() |> ReadDocument.settings(Context.new(team, now))

    ReadDocument.needed(doc, values, read)
  end

  defp fix_text(:member), do: "Ask a team admin to add what is missing."
  defp fix_text(:team_admin), do: "Add what is missing in team settings."

  defp refusal_text(:letters_off), do: "Your team has membership letters turned off."
  defp refusal_text(:id_cards_off), do: "ID cards are off. Email support@sarduty.com to ask."
  defp refusal_text(:not_current), do: "Only a current member can get a membership letter."
end
