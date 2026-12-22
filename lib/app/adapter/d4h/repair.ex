defmodule App.Adapter.D4H.Repair do
  alias App.Adapter.D4H.Parse

  # One of the team's equipment repairs, for the scan before #1258: which parts are filled
  # in, never the title, the description, or who has it.
  defstruct d4h_repair_id: nil,
            completed?: false,
            planned?: false,
            created_at: nil,
            completed_at: nil,
            cause?: false,
            assigned?: false,
            due?: false,
            cost?: false,
            description?: false,
            from_inspection?: false

  def build(record) do
    %__MODULE__{
      d4h_repair_id: record["id"],
      completed?: record["status"] == "COMPLETED",
      planned?: record["cause"] == "PLANNED_MAINTENANCE",
      created_at: Parse.datetime(record["createdAt"]),
      completed_at: Parse.optional_datetime(record["completedAt"]),
      cause?: record["cause"] not in [nil, "UNKNOWN"],
      assigned?: id?(record["assigned"]),
      due?: record["dueAt"] != nil,
      cost?: is_number(record["cost"]) and record["cost"] > 0,
      description?: record["description"] not in [nil, ""],
      from_inspection?: id?(record["originator"])
    }
  end

  # D4H may send an empty link as a resource with no id, as it does an item's brand.
  defp id?(%{"id" => id}), do: id != nil
  defp id?(_resource), do: false
end
