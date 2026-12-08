defmodule Web.PhotoAsk do
  @moduledoc """
  What a page that asks members for a photo says (#1030): its confirm, and why a member
  cannot be asked. A member's ID card tab asks one, and Members asks the checked ones.
  The rows are App.Operation.AskForPhoto.plan/4's.
  """
  import Web.Components.Messages, only: [name_them?: 1, names_or_count: 2, send_confirm: 4]

  alias App.Model.Member
  alias App.Operation.AskForPhoto
  alias Service.Format

  @exception "I know members asked in the last 7 days should not be asked again. I'm making an exception."

  @doc """
  The `data-confirm` attributes of the button that asks the `rows` that can be asked. One
  asked in the last 7 days makes it an exception (/styles/confirm-dialog#exception): the
  confirm says who, and waits on its check box.
  """
  def confirm(rows, now, timezone) do
    rows = AskForPhoto.askable(rows)
    recent = Enum.filter(rows, & &1.recent?)
    send_confirm(length(rows), question(rows), [gets(rows)], again(recent, now, timezone))
  end

  @doc "The ids of the members confirm/3 says were asked lately, for AskForPhoto.call/5."
  def acknowledged(rows),
    do: for(%{recent?: true, member: member} <- AskForPhoto.askable(rows), do: member.id)

  @doc "What the page says when AskForPhoto.call/5 asked nobody: who was asked since it planned."
  def asked_since(rows) do
    who = rows |> Enum.map(& &1.member.name) |> names_or_count(members(length(rows)))
    was = if length(rows) == 1, do: "was", else: "were"

    "#{who} #{was} asked since this page opened, so nobody was asked. Ask again to make an exception."
  end

  defp question(rows) do
    who = rows |> Enum.map(& &1.member.name) |> names_or_count(members(length(rows)))
    "Ask #{who} for a photo?"
  end

  defp gets([%{member: member}]),
    do: "#{Member.first_name(member)} gets an email with a link to add one. No login needed."

  defp gets(_rows), do: "Each gets an email with a link to add one. No login needed."

  defp again([], _now, _timezone), do: nil
  defp again(rows, now, timezone), do: {again_text(rows, now, timezone), @exception}

  defp again_text([row], now, timezone),
    do: "#{row.member.name} was asked #{asked_when(row, now, timezone)}."

  defp again_text(rows, _now, _timezone) do
    days = Format.days(AskForPhoto.recent_days())

    if name_them?(rows) do
      "#{rows |> Enum.map(& &1.member.name) |> Format.and_list()} were asked in the last #{days}."
    else
      "#{length(rows)} of them were asked in the last #{days}."
    end
  end

  # "2 days ago", "yesterday", "3 hours ago".
  defp asked_when(row, now, timezone) do
    {first, rest} = row.asked_at |> Format.time_ago(now, timezone) |> String.split_at(1)
    String.downcase(first) <> rest
  end

  @doc "Why the row's member cannot be asked, after their name, or nil for one who can."
  def why_not(%{reason: nil}), do: nil
  def why_not(%{reason: :no_email}), do: "has no email, so cannot be asked"
  def why_not(%{reason: :retiring}), do: "is retiring, so is not asked"
  def why_not(%{reason: :left}), do: "is retired, so is not asked"
  def why_not(%{reason: :not_a_person}), do: "is not a person, so is not asked"

  @doc ~s("1 member", "3 members".)
  def members(count), do: Format.count(count, one: "%d member", many: "%d members")
end
