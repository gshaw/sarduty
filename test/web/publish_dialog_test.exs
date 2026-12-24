defmodule Web.PublishDialogTest do
  use ExUnit.Case, async: true

  alias App.Model.Activity
  alias Web.PublishDialog

  @activity %Activity{title: "Missing hiker", activity_kind: "incident"}

  defp fields(titles), do: Enum.map(titles, &%{title: &1})

  test "names 1 to 3 empty fields, then 3 and a count" do
    one = fields(["Agency File #"])
    assert PublishDialog.missing_question(@activity, one) == "Missing hiker needs 1 more field"

    assert PublishDialog.missing_body(@activity, one) ==
             "Agency File # is empty. An incident cannot be published without it."

    assert PublishDialog.missing_body(@activity, fields(["Agency File #", "Region"])) ==
             "Agency File # and Region are empty. An incident cannot be published without them."

    many = fields(["Agency File #", "Region", "Task Type" | List.duplicate("Other", 17)])
    assert PublishDialog.missing_question(@activity, many) == "Missing hiker needs 20 more fields"

    assert PublishDialog.missing_body(@activity, many) ==
             "Agency File #, Region, Task Type, and 17 more are empty. An incident cannot be published without them."
  end

  test "a line for attendance not sent and one for travel not set" do
    assert PublishDialog.left_lines(%{not_sent: 0, travel: %{rows: 6, not_set: 0}}) == []

    assert PublishDialog.left_lines(%{not_sent: 5, travel: %{rows: 6, not_set: 1}}) == [
             "Attendance recorded for 5 members is not sent. It cannot be sent while the activity is published.",
             "1 of 6 attendance rows has no travel set."
           ]

    assert ["2 of 2 attendance rows have no travel set."] =
             PublishDialog.left_lines(%{not_sent: 0, travel: %{rows: 2, not_set: 2}})
  end
end
