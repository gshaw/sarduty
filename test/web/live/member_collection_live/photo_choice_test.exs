defmodule Web.MemberCollectionLive.PhotoChoiceTest do
  # Ask for a photo under the Members table (#1030): the hint, the button, and why it
  # waits. cspell:ignore Okafor
  use ExUnit.Case, async: true

  alias App.Model.Member
  alias Web.MemberCollectionLive.PhotoChoice

  defp row(id, name, reason \\ nil),
    do: %{
      member: %Member{id: id, name: name},
      ask: nil,
      asked_at: nil,
      reason: reason,
      recent?: false
    }

  defp avery, do: row(1, "Avery Chen")
  defp cameron, do: row(2, "Cameron Ruiz")
  defp riley, do: row(3, "Riley Okafor", :no_email)
  defp sam, do: row(4, "Sam Rivera", :retiring)

  defp many(n, reason), do: for(id <- 1..n, do: row(id, "Member #{id}", reason))

  describe "hint/1" do
    test "with nothing checked, the sentence without counts" do
      assert PhotoChoice.hint([]) ==
               "Emails each of the checked a link to add their photo, with no login."
    end

    test "counts who it reaches, and says who it skips: one with why, then names, then a count" do
      assert PhotoChoice.hint([avery()]) ==
               "Emails the 1 checked a link to add their photo, with no login."

      assert PhotoChoice.hint([avery(), cameron()]) ==
               "Emails all 2 checked a link to add their photo, with no login."

      assert PhotoChoice.hint([avery(), riley()]) ==
               "Emails 1 of the 2 checked a link to add their photo, with no login. " <>
                 "Riley Okafor has no email, so cannot be asked."

      assert PhotoChoice.hint([avery(), riley(), sam()]) ==
               "Emails 1 of the 3 checked a link to add their photo, with no login. " <>
                 "Riley Okafor and Sam Rivera cannot be asked."

      assert PhotoChoice.hint([avery() | many(4, :no_email)]) ==
               "Emails 1 of the 5 checked a link to add their photo, with no login. " <>
                 "4 cannot be asked."
    end

    test "when it reaches nobody, why" do
      assert PhotoChoice.hint([sam()]) == "Sam Rivera is retiring, so is not asked."
      assert PhotoChoice.hint([riley(), sam()]) == "Nobody checked can be asked."
    end
  end

  test "waiting/1 is why the button is greyed, or nil when someone can be asked" do
    assert PhotoChoice.waiting([avery(), riley()]) == nil
    assert PhotoChoice.waiting([riley()]) == "Riley Okafor has no email, so cannot be asked."
    assert PhotoChoice.waiting([riley(), sam()]) == "Nobody checked can be asked."
  end

  test "button_text/1 counts the members it asks" do
    assert PhotoChoice.button_text(0) == "Ask for a photo"
    assert PhotoChoice.button_text(1) == "Ask 1 member"
    assert PhotoChoice.button_text(12) == "Ask 12 members"
  end
end
