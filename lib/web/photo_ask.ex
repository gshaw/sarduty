defmodule Web.PhotoAsk do
  @moduledoc """
  What a page that asks for a photo says (#1030). A member's ID card tab asks one member,
  with App.Operation.AskForPhoto.plan/4's row for them. The Features tab asks everyone
  with no photo, with AskForPhoto.missing/1's rows. All pure.
  """
  import Web.Components.Messages,
    only: [name_them?: 1, names_or_count: 2, send_confirm: 3, send_confirm: 4]

  alias App.Model.Member
  alias Service.Format

  @exception "I know members asked in the last 7 days should not be asked again. I'm making an exception."

  @doc """
  The `data-confirm` attributes of the ID card tab's Ask for a photo, for the member's
  `row`. One asked in the last 7 days makes it an exception
  (/styles/confirm-dialog#exception): the confirm says when, and waits on its check box.
  """
  def confirm(%{member: member} = row, now, timezone) do
    again =
      if row.recent?,
        do: {"#{member.name} was asked #{asked_when(row, now, timezone)}.", @exception}

    send_confirm(
      1,
      "Ask #{member.name} for a photo?",
      ["#{Member.first_name(member)} gets an email with a link to add one. No login needed."],
      again
    )
  end

  @doc "The ids of the members confirm/3 says were asked lately, for AskForPhoto.call/5."
  def acknowledged(%{recent?: true, reason: nil, member: member}), do: [member.id]
  def acknowledged(_row), do: []

  @doc "What the page says when AskForPhoto.call/5 asked nobody: who was asked since it planned."
  def asked_since([row]),
    do:
      "#{row.member.name} was asked since this page opened, so nobody was asked. Ask again to make an exception."

  @doc """
  The Features tab's line under Member photos: how many have no photo, who of them was
  asked already, and who cannot be asked.
  """
  def missing_text(%{missing: missing, asked: asked, cannot: cannot}, now, timezone) do
    count = missing |> length() |> Format.count(one: "%d member has", many: "%d members have")
    Enum.join(["#{count} no photo." | left_out(asked, cannot, now, timezone, "")], " ")
  end

  @doc ~s(The Features tab's button: "Ask 2 members for a photo".)
  def missing_button(%{to_ask: rows}), do: "Ask #{members(length(rows))} for a photo"

  @doc """
  The `data-confirm` attributes of the Features tab's ask: who gets an email, named up to
  3, then who it leaves out (/styles/confirm-dialog#many). A member with an open ask is
  left out, so it has no exception to confirm.
  """
  def missing_confirm(%{to_ask: rows, asked: asked, cannot: cannot}, now, timezone) do
    lines = [gets(rows) | left_out(asked, cannot, now, timezone, ", so this leaves them out")]

    rows
    |> length()
    |> send_confirm("Ask #{members(length(rows))} for a photo?", lines)
    |> Map.put("data-confirm-button", "Ask for a photo")
  end

  @gets "an email with a link to add one. No login needed."

  defp gets([row]), do: "#{row.member.name} gets #{@gets}"

  defp gets(rows) do
    if name_them?(rows),
      do: "#{rows |> Enum.map(& &1.member.name) |> Format.and_list()} each get #{@gets}",
      else: "Each gets #{@gets}"
  end

  # Who was asked already, then who cannot be asked: a line for each that has anyone.
  defp left_out(asked, cannot, now, timezone, so) do
    Enum.reject([asked_text(asked, now, timezone, so), cannot_text(cannot)], &is_nil/1)
  end

  defp asked_text([], _now, _timezone, _so), do: nil

  defp asked_text([row], now, timezone, so),
    do: "#{row.member.name} was asked #{asked_when(row, now, timezone)}#{so}."

  defp asked_text(rows, _now, _timezone, so), do: "#{who(rows)} were asked already#{so}."

  defp cannot_text([]), do: nil
  defp cannot_text([row]), do: "#{row.member.name} #{why_not(row)}."
  defp cannot_text(rows), do: "#{who(rows)} have no email, so cannot be asked."

  defp who(rows), do: rows |> Enum.map(& &1.member.name) |> names_or_count(members(length(rows)))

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
