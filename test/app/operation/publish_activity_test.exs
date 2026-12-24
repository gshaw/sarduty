defmodule App.Operation.PublishActivityTest do
  use ExUnit.Case, async: true

  alias App.Model.Activity
  alias App.Model.CustomField
  alias App.Model.CustomFieldBundle
  alias App.Operation.PublishActivity

  @now ~U[2026-10-02 12:00:00Z]

  defp activity(attrs \\ %{}) do
    struct!(
      %Activity{
        d4h_activity_id: 50,
        activity_kind: "incident",
        title: "Missing hiker",
        started_at: ~U[2026-10-01 21:00:00Z],
        finished_at: ~U[2026-10-02 00:00:00Z],
        custom_values: %{},
        is_published: false
      },
      attrs
    )
  end

  defp field(id, attrs \\ %{}) do
    struct!(
      %CustomField{
        d4h_custom_field_id: id,
        target: "incident",
        title: "Field #{id}",
        field_type: "text",
        required: true,
        bundle: nil
      },
      attrs
    )
  end

  defp stopped_by(attrs, fields),
    do: attrs |> activity() |> PublishActivity.stopped_by(fields, @now)

  describe "stopped_by/3" do
    test "a finished draft with its required fields filled in goes" do
      activity = activity(%{custom_values: %{"1" => "PROS 1"}})
      fields = [field(1), field(2, %{required: false})]
      assert PublishActivity.stopped_by(activity, fields, @now) == :ok
    end

    test "empty required fields stop it, restricted ones too, as Change fields lists them" do
      bundle = %CustomFieldBundle{owner_type: "Team", owner_id: 1, d4h_bundle_id: 9, ordering: 0}
      fields = [field(1, %{bundle: bundle}), field(2, %{restricted: true}), field(3)]
      activity = activity(%{custom_values: %{"3" => "x"}})

      assert {:missing, missing} = PublishActivity.stopped_by(activity, fields, @now)
      assert Enum.map(missing, & &1.d4h_custom_field_id) == [2, 1]
    end

    test "only an incident's fields are checked, once they are copied" do
      fields = [field(1)]

      assert stopped_by(%{activity_kind: "event"}, fields) == :ok
      assert stopped_by(%{custom_values: nil}, fields) == :ok
    end

    test "an activity under way, published, or deleted" do
      for {attrs, text} <- [
            {%{finished_at: ~U[2026-10-02 12:00:01Z]}, "once it has finished"},
            {%{is_published: true}, "published already"},
            {%{deleted_at: @now}, "deleted"}
          ] do
        assert {:error, error} = stopped_by(attrs, [])
        assert error =~ text
      end
    end
  end

  test ~s[a publish sends a tracking number, "" when the copy has none (#766)] do
    row = PublishActivity.row(activity(), true)
    assert row.action == :update_activity
    assert row.d4h_record_id == 50
    assert row.new_value == %{"published" => true, "tracking_number" => ""}

    numbered = activity(%{tracking_number: "CR-4113"})
    assert PublishActivity.row(numbered, true).new_value == %{"published" => true}
    assert PublishActivity.row(activity(), false).new_value == %{"published" => false}
  end
end
