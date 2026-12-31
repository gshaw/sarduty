defmodule App.Adapter.D4H.Document do
  alias App.Adapter.D4H.Parse

  # `restricted?` is true unless D4H says UNRESTRICTED, so a file D4H doesn't describe is
  # a team admin's (#1184 R49).
  defstruct d4h_document_id: nil,
            title: nil,
            file_extension: nil,
            file_size: nil,
            file_type: nil,
            available_sizes: [],
            d4h_target_id: nil,
            target_kind: nil,
            restricted?: true,
            created_at: nil,
            updated_at: nil,
            d4h_created_by_member_id: nil

  def build(record) do
    %__MODULE__{
      d4h_document_id: record["id"],
      d4h_target_id: get_in(record, ["targetResource", "id"]),
      target_kind: target_kind(get_in(record, ["targetResource", "resourceType"])),
      title: record["title"],
      file_extension: record["fileExt"],
      file_size: record["fileSize"],
      file_type: record["fileType"],
      available_sizes: record["availableSizes"],
      restricted?: record["restricted"] != "UNRESTRICTED",
      created_at: Parse.precise_datetime(record["createdAt"]),
      updated_at: Parse.precise_datetime(record["updatedAt"]),
      d4h_created_by_member_id: Parse.member_id(record["createdBy"] || %{})
    }
  end

  defp target_kind("Event"), do: :event
  defp target_kind("Exercise"), do: :exercise
  defp target_kind("Incident"), do: :incident
  defp target_kind("Equipment"), do: :equipment_item
  defp target_kind("EquipmentModel"), do: :equipment_model
  defp target_kind("Member"), do: :member
  defp target_kind(_other), do: nil
end
