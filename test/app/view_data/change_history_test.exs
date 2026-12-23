defmodule App.ViewData.ChangeHistoryTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.D4HChange
  alias App.ViewData.ChangeHistory

  @tz "America/Vancouver"

  defp describe_change(attrs, page \\ :member) do
    D4HChange |> struct(attrs) |> ChangeHistory.describe(page, @tz)
  end

  test "off call time sent to D4H is not on the member's page (#1267)" do
    team = team_fixture()
    member = member_fixture(team)
    now = DateTime.utc_now()

    rows =
      for action <- [:add_off_call, :add_on_call, :retire_member],
          do: %ChangeSetRow{member_id: member.id, action: action, new_value: %{}}

    set = ChangeSet.propose!(%ChangeSet{team_id: team.id, source: :on_call}, rows)
    for row <- set.rows, do: ChangeSetRow.record!(row, {:applied, nil}, now)

    assert [%{text: "Marked as retired in SAR Duty"}] = ChangeHistory.for_member(team, member)
  end

  test "attendance names the activity on a member's page and the member on an activity's" do
    change = %{
      record_kind: :attendance,
      action: :changed,
      fields: ["status"],
      old_value: %{"status" => "absent"},
      new_value: %{"status" => "attending"},
      activity: %{title: "Rope rescue"},
      member: %{name: "Jane Doe"}
    }

    assert describe_change(change, :member) == "Rope rescue attendance changed: attended"
    assert describe_change(change, :activity) == "Jane Doe attendance changed: attended"
  end

  # The same words as a removal in SAR Duty (#704), not as if the activity went.
  test "a row removed in D4H reads Removed from on the member's page" do
    change = %{
      record_kind: :attendance,
      action: :removed,
      activity: %{title: "Rope rescue"},
      member: %{name: "Jane Doe"}
    }

    assert describe_change(change, :member) == "Removed from Rope rescue"
    assert describe_change(change, :activity) == "Jane Doe removed from attendance"
  end

  test "an award shows its expiry in the team's time zone" do
    assert describe_change(%{
             record_kind: :award,
             action: :changed,
             label: "First Aid",
             fields: ["ends_at"],
             new_value: %{"ends_at" => "2026-10-03T03:00:00Z"}
           }) == "First Aid expiry changed. Expires Oct 2, 2026."
  end

  test "contact details are named once, without values" do
    assert describe_change(%{
             record_kind: :member,
             action: :changed,
             fields: ["email", "phone"],
             old_value: %{},
             new_value: %{}
           }) == "Contact details changed"
  end

  test "an emergency contact is named once, without values" do
    assert describe_change(%{
             record_kind: :member,
             action: :changed,
             fields: ["primary_emergency_contact", "secondary_emergency_contact"],
             old_value: %{},
             new_value: %{}
           }) == "Emergency contact changed"
  end

  test "a member's own save says what changed, without values" do
    row = fn new_value ->
      ChangeHistory.describe_row(
        %ChangeSetRow{action: :update_member, new_value: new_value},
        :member
      )
    end

    assert row.(%{"primary_emergency_contact" => %{"name" => "Sam"}}) ==
             "Emergency contact changed in SAR Duty"

    assert row.(%{"address" => "2 Oak Ave", "secondary_emergency_contact" => %{}}) ==
             "Contact details changed in SAR Duty. Emergency contact changed in SAR Duty"

    assert row.(%{"name" => "Jane"}) == "Details changed in SAR Duty"
  end

  test "a deleted group's row names its members and rules (#651)" do
    row = fn old_value ->
      ChangeHistory.describe_row(
        %ChangeSetRow{action: :delete_group, old_value: old_value},
        :member
      )
    end

    assert row.(%{
             "title" => "MIT 2026",
             "members" => ["Alex Rivera", "Bo Tanaka"],
             "rules" => ["In MIT Applicants", "Not in LOA"]
           }) == "Deleted MIT 2026: 2 members; rules: In MIT Applicants, Not in LOA"

    assert row.(%{"title" => "Swiftwater", "members" => [], "rules" => []}) ==
             "Deleted Swiftwater: 0 members"

    assert row.(%{"title" => "Old group"}) == "Deleted Old group"
  end

  # On the member's page it reads as them coming off, not the activity going (#704).
  test "a removed row says who came off what" do
    row = %ChangeSetRow{
      action: :delete_attendance,
      member: %App.Model.Member{name: "Drew Patel"},
      change_set: %App.Model.ChangeSet{activity: %App.Model.Activity{title: "BBQ"}}
    }

    assert ChangeHistory.describe_row(row, :member) == "Removed from BBQ"
    assert ChangeHistory.describe_row(row, :activity) == "Drew Patel removed"
    assert ChangeHistory.source_label(:remove) == "Remove members"
  end

  # #876: a change says what the use was and what it is now.
  test "an equipment change reads as the old use and the new" do
    row = fn old, new ->
      ChangeHistory.describe_row(
        %ChangeSetRow{
          action: :update_equipment_usage,
          old_value: Map.put(old, "title", "SF07 Transit Van"),
          new_value: Map.put(new, "title", "SF07 Transit Van")
        },
        :activity
      )
    end

    assert row.(%{"minutes" => 0, "km" => 38}, %{"minutes" => nil, "km" => 52}) ==
             "SF07 Transit Van: 38 km → 52 km"

    assert row.(%{"minutes" => 0, "km" => nil}, %{"minutes" => nil, "km" => 52}) ==
             "SF07 Transit Van: none → 52 km"

    assert row.(%{"minutes" => 191, "km" => nil}, %{"minutes" => 240, "km" => nil}) ==
             "SF07 Transit Van: #{Service.Format.duration(191)} → #{Service.Format.duration(240)}"
  end

  # Sent before the start, so never "attended" (#444).
  test "a member's reply reads in the reply words" do
    reply = fn status, page ->
      ChangeHistory.describe_row(
        %ChangeSetRow{
          action: :update_attendance,
          new_value: %{"status" => status},
          member: %App.Model.Member{name: "Sam Rivera"},
          change_set: %App.Model.ChangeSet{
            source: :member,
            activity: %App.Model.Activity{title: "Training night"}
          }
        },
        page
      )
    end

    assert reply.("ATTENDING", :activity) == "Sam Rivera signed up"
    assert reply.("ABSENT", :activity) == "Sam Rivera can't make it"
    assert reply.("ATTENDING", :member) == "Signed up for Training night"
    assert reply.("ABSENT", :member) == "Can't make it to Training night"
  end

  test "D4H access changes use D4H's names" do
    access = fn from, to ->
      describe_change(%{
        record_kind: :member,
        action: :changed,
        fields: ["d4h_permission"],
        old_value: %{"d4h_permission" => from},
        new_value: %{"d4h_permission" => to}
      })
    end

    assert access.(1, 2) == "Access changed from Editor to Member"
    assert access.(2, 3) == "Access changed from Member to Member+"
    assert access.(3, 4) == "Access changed from Member+ to No access"
  end

  test "a deleted group keeps its name" do
    assert describe_change(%{record_kind: :group_membership, action: :removed, label: "Callout"}) ==
             "Removed from the Callout group"
  end

  test "an activity deleted in D4H" do
    assert describe_change(
             %{
               record_kind: :activity,
               action: :changed,
               fields: ["deleted_at"],
               new_value: %{"deleted_at" => "2026-10-03T03:00:00Z"}
             },
             :activity
           ) == "Deleted"
  end

  test "custom field values are named by title (#681)" do
    assert describe_change(
             %{
               record_kind: :activity,
               action: :changed,
               fields: ["custom_values"],
               new_value: %{"custom_values" => %{"Primary Cause" => "Dementia", "Area" => nil}}
             },
             :activity
           ) == "Area cleared. Primary Cause changed to Dementia"
  end

  describe "an activity's own saves (#447)" do
    defp activity_row(action, old_value, new_value) do
      ChangeHistory.describe_row(
        %ChangeSetRow{
          action: action,
          old_value: old_value,
          new_value: new_value,
          change_set: %App.Model.ChangeSet{source: :edit}
        },
        :activity,
        @tz
      )
    end

    test "a numbers-only save says from what to what" do
      assert activity_row(:update_activity, %{"enough_at" => 8, "full_at" => nil}, %{
               "enough_at" => 10,
               "full_at" => 14
             }) == "Enough at changed from 8 to 10. Full at set to 14"

      assert activity_row(:update_activity, %{"enough_at" => 8}, %{"enough_at" => nil}) ==
               "Enough at cleared"
    end

    test "a save names each box it changed, in the form's order" do
      old = %{"title" => "Pancake breakfast", "hours" => "primary", "tracking_number" => "26-104"}

      new = %{
        "title" => "Pancake breakfast (Nov)",
        "full_at" => 14,
        "description" => "<p>Bring an apron.</p>",
        "place" => "Hall",
        "location" => "49.1,-123.1",
        "started_at" => "2026-11-07T17:00:00Z",
        "finished_at" => "2026-11-07T21:00:00Z",
        "published" => true,
        "tag_ids" => [2],
        "hours" => "secondary",
        "tracking_number" => "26-105"
      }

      assert activity_row(:update_activity, old, new) ==
               Enum.join(
                 [
                   "Title changed from Pancake breakfast to Pancake breakfast (Nov)",
                   "Start changed to Nov 7, 2026, 10:00",
                   "Finish changed to Nov 7, 2026, 14:00",
                   "Full at set to 14",
                   "Address changed",
                   "Tax credit hours changed from Primary to Secondary",
                   "Tracking number changed from 26-104 to 26-105",
                   "Description changed",
                   "Published"
                 ],
                 ". "
               )
    end

    test "a tracking number set or cleared, and a pin moved alone" do
      assert activity_row(:update_activity, %{"tracking_number" => nil}, %{
               "tracking_number" => "26-105"
             }) == "Tracking number set to 26-105"

      assert activity_row(:update_activity, %{"tracking_number" => "26-105"}, %{
               "tracking_number" => nil
             }) == "Tracking number cleared"

      # A publish sends "" for none (#766), which no person changed.
      assert activity_row(:update_activity, %{"tracking_number" => nil}, %{
               "tracking_number" => "",
               "published" => true
             }) == "Published"

      assert activity_row(:update_activity, %{}, %{"location" => nil}) == "Address changed"
      assert activity_row(:update_activity, %{}, %{"published" => false}) == "No longer published"
    end

    test "a save from before kept no hours choice" do
      assert activity_row(:update_activity, %{"kind" => "exercise"}, %{"tag_ids" => [1]}) ==
               "Tax credit hours changed"
    end

    test "a key no box sends, and Change fields, keep their lines" do
      assert activity_row(:update_activity, %{}, %{"title" => "Nav", "shared" => false}) ==
               "Details changed in SAR Duty"

      assert activity_row(:update_activity, %{}, %{"custom_values" => %{"1" => "x"}}) ==
               "Fields changed in SAR Duty"
    end

    test "a chore send keeps its line: its old value holds only the kind" do
      row = %ChangeSetRow{
        action: :update_activity,
        old_value: %{"kind" => "event"},
        new_value: %{"title" => "Admin chores", "tracking_number" => ""},
        change_set: %App.Model.ChangeSet{source: :chores}
      }

      assert ChangeHistory.describe_row(row, :activity, @tz) == "Details changed in SAR Duty"
    end

    test "an add names the numbers it set" do
      assert activity_row(:create_activity, %{}, %{"title" => "Pancake breakfast"}) ==
               "Added in SAR Duty"

      assert activity_row(:create_activity, %{}, %{
               "title" => "Pancake breakfast",
               "enough_at" => 10
             }) ==
               "Added in SAR Duty. Enough at set to 10"
    end
  end

  test "a finish seen in D4H uses the form's word" do
    assert describe_change(
             %{
               record_kind: :activity,
               action: :changed,
               fields: ["finished_at"],
               new_value: %{"finished_at" => "2026-11-07T21:00:00Z"}
             },
             :activity
           ) == "Finish changed to Nov 7, 2026, 14:00"
  end

  describe "an equipment item (#1014)" do
    defp item_change(fields, old, new) do
      describe_change(
        %{
          record_kind: :equipment_item,
          action: :changed,
          fields: fields,
          old_value: old,
          new_value: new
        },
        :equipment_item
      )
    end

    defp item_row(old, new) do
      ChangeHistory.describe_row(
        %ChangeSetRow{
          action: :update_equipment_item,
          old_value: old,
          new_value: new,
          change_set: %{source: :edit}
        },
        :equipment_item,
        @tz
      )
    end

    test "a change seen in D4H says each field in the page's order" do
      assert item_change(
               ["status", "title", "where", "cost_per_km_cents"],
               %{
                 "title" => "Rescue 1",
                 "status" => "operational",
                 "where" => "Yard",
                 "cost_per_km_cents" => 67
               },
               %{
                 "title" => "Rescue 1 (old)",
                 "status" => "unserviceable",
                 "where" => "Sam Rivera",
                 "cost_per_km_cents" => 70
               }
             ) ==
               "Name changed from Rescue 1 to Rescue 1 (old). " <>
                 "Status changed from in service to unserviceable. " <>
                 "Moved from Yard to Sam Rivera. Cost per km changed from $0.67 to $0.70"
    end

    test "a category, cost, and custom field set or cleared" do
      assert item_change(
               ["kind", "cost_per_hour_cents", "custom_values"],
               %{"kind" => nil, "cost_per_hour_cents" => 2500, "custom_values" => %{}},
               %{
                 "kind" => "Radio",
                 "cost_per_hour_cents" => nil,
                 "custom_values" => %{"Last serviced" => "Nov 3, 2026", "Notes" => nil}
               }
             ) ==
               "Category changed from none to Radio. Last serviced changed to Nov 3, 2026. " <>
                 "Notes cleared. Cost per hour cleared"
    end

    test "a retire says its day, reason, and note, and a return says so (#1149)" do
      retire = fn new ->
        ChangeHistory.describe_row(
          %ChangeSetRow{action: :retire_equipment_item, new_value: new, change_set: %{}},
          :equipment_item,
          @tz
        )
      end

      assert retire.(%{
               "retired_at" => "2026-12-03T07:00:00Z",
               "reason" => "Expired",
               "note" => "Cracked case"
             }) == "Retired on Dec 3, 2026. Reason: Expired. Note: Cracked case"

      assert retire.(%{"retired_at" => "2026-12-03T07:00:00Z"}) == "Retired on Dec 3, 2026"

      assert ChangeHistory.describe_row(
               %ChangeSetRow{action: :return_equipment_item, new_value: %{}},
               :equipment_item,
               @tz
             ) == "Returned to service"
    end

    test "an item added in D4H" do
      assert describe_change(%{record_kind: :equipment_item, action: :added}, :equipment_item) ==
               "Item added"
    end

    test "Change item says what changed and to what" do
      assert item_row(
               %{"status" => "operational", "barcode" => nil},
               %{"status" => "lost", "barcode" => "SF0119"}
             ) == "Status changed from in service to lost. Barcode set to SF0119"

      assert item_row(%{"expires_at" => nil}, %{"expires_at" => "2027-01-31T08:00:00Z"}) ==
               "Expiry changed to Jan 31, 2027"
    end

    test "Change item names a brand or model only when it changed (#1142)" do
      assert item_row(
               %{"brand" => "Kenwood", "model" => nil},
               %{"brand" => "Motorola", "model" => nil}
             ) == "Brand changed from Kenwood to Motorola"

      assert item_row(
               %{"brand" => "motorola", "model" => "APX 900"},
               %{"brand" => "Motorola", "model" => "APX 8000"}
             ) == "Model changed from APX 900 to APX 8000"
    end

    test "a row with nothing a sentence names keeps its line" do
      assert item_row(%{}, %{"is_critical" => true}) == "Changed in SAR Duty"
    end

    test "notes say they changed, never what they say (#1149)" do
      assert item_row(%{"notes" => nil}, %{"notes" => "Dented"}) == "Notes changed"
    end
  end
end
