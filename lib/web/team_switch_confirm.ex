defmodule Web.TeamSwitchConfirm do
  @moduledoc """
  The confirms before the four changes that email a team's team admins (#512, #1128):
  turning its ID cards on or off, on Adminland's team page and an organization's, and
  adding it to an organization or removing it. Each ends with who gets the email, from
  `recipients`, App.Mailer.TeamAdminMailer.recipients/2: up to 3 by name for a SAR Duty
  admin (`names?`), else a count, since an organization admin never sees a team's people
  (/styles/confirm-dialog#many). Pure.
  """

  alias App.Model.Activity
  alias Service.Format
  alias Web.Components.Messages

  @doc "Who gets the email, the last line of each confirm."
  def recipients_line([], _names?),
    do: "Nobody gets an email: none of its team admins has logged in to SAR Duty yet."

  def recipients_line(recipients, names?) do
    names = Enum.map(recipients, & &1.name)

    cond do
      !names? or !Messages.name_them?(names) ->
        "Emails #{Format.count(length(recipients), one: "%d team admin who uses SAR Duty", many: "%d team admins who use SAR Duty")}."

      length(names) == 1 ->
        "Emails #{hd(names)}, its team admin who uses SAR Duty."

      true ->
        "Emails #{Format.and_list(names)}, its team admins who use SAR Duty."
    end
  end

  @doc "Turn on ID cards."
  def id_cards_on(team, recipients, names?) do
    %{
      "data-confirm" =>
        "Turn on ID cards for #{team.name}? Members add their card from Your membership. #{recipients_line(recipients, names?)}",
      "data-confirm-button" => "Turn on ID cards"
    }
  end

  @doc "Turn off ID cards cancels the team's `cards`."
  def id_cards_off(team, cards, recipients, names?) do
    cards_text = Format.count(cards, one: "%d ID card", many: "%d ID cards")

    Map.merge(
      %{
        "data-confirm" =>
          "Turn off ID cards for #{team.name}? This cancels its #{cards_text}. #{recipients_line(recipients, names?)}"
      },
      Messages.confirm_check(cards, "I understand #{cards_text} stop working.")
    )
  end

  @doc "Remove the team from its organization."
  def remove_team(team, organization, recipients, names?) do
    %{
      "data-confirm" =>
        "Remove #{team.name} from #{organization.short_name}? #{recipients_line(recipients, names?)}"
    }
  end

  @doc "Add a team to the organization: `{question, body}` for the page's own dialog."
  def add_team(team, organization, recipients, names?) do
    hours =
      if organization |> Activity.organization_hours_tags() |> Map.values() |> Enum.any?(),
        do: ", and its tax credit letters count #{organization.short_name}'s hours tags",
        else: ""

    {"Add #{team.name} to #{organization.short_name}?",
     "Its ID cards name #{organization.name}#{hours}. #{recipients_line(recipients, names?)}"}
  end
end
