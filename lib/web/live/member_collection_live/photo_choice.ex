defmodule Web.MemberCollectionLive.PhotoChoice do
  @moduledoc """
  The words for Ask for a photo under the Members table (#1030), on a team with Member
  photos on: the choice's hint, the button, and why it waits. The rows are
  App.Operation.AskForPhoto.plan/4's for the checked members, the same sums the click
  runs. The confirm is Web.PhotoAsk.confirm/3, the one a member's ID card tab asks with.
  The list follows writing.md's Choices for checked rows. All pure.
  """

  alias App.Operation.AskForPhoto
  alias Service.Format
  alias Web.Components.Messages
  alias Web.MemberCollectionLive.GroupChoice
  alias Web.PhotoAsk

  @doc "The list's label."
  def label, do: "Ask for a photo"

  @doc """
  The line under the choice: what the checked get, with counts, and who it skips. When
  nobody checked can be asked, why: "Avery Chen has no email, so cannot be asked."
  """
  def hint([]), do: "Emails each of the checked a link to add their photo, with no login."

  def hint(rows) do
    case AskForPhoto.askable(rows) do
      [] ->
        nobody(rows)

      askable ->
        reach = askable |> length() |> GroupChoice.reach(length(rows))
        skipped = rows |> Enum.filter(& &1.reason) |> skipped()
        "Emails #{reach} a link to add their photo, with no login." <> skipped
    end
  end

  @doc "Why the button is greyed, for the hint beside it, or nil when someone can be asked."
  def waiting(rows), do: if(AskForPhoto.askable(rows) == [], do: nobody(rows))

  @doc ~s(The button for `count` members it asks: "Ask 3 members", or the label for 0.)
  def button_text(0), do: label()
  def button_text(count), do: "Ask #{PhotoAsk.members(count)}"

  defp nobody([row]), do: "#{row.member.name} #{PhotoAsk.why_not(row)}."
  defp nobody(_rows), do: "Nobody checked can be asked."

  # Who it skips, after a space: one with why, then by name up to 3, then a count.
  defp skipped([]), do: ""
  defp skipped([row]), do: " #{row.member.name} #{PhotoAsk.why_not(row)}."

  defp skipped(rows) do
    names = rows |> Enum.map(& &1.member.name) |> Enum.sort()

    if Messages.name_them?(names),
      do: " #{Format.and_list(names)} cannot be asked.",
      else: " #{length(names)} cannot be asked."
  end
end
