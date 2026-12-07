defmodule App.Adapter.D4H.SafetyReport do
  alias App.Adapter.D4H.Parse

  # One of the team's health and safety reports (#841). D4H keeps neither who approved
  # one nor when: an approved report's approvedAt is always 1970-01-01, and an
  # unapproved one's is null (live test 5). The texts are kept as typed, tags and line
  # breaks included (live test 2).
  defstruct d4h_safety_report_id: nil,
            approved: false,
            starts_at: nil,
            description: nil,
            cause: nil,
            measures: nil,
            address: nil,
            coordinate: nil,
            d4h_activity_id: nil,
            d4h_category_id: nil,
            d4h_severity_id: nil,
            custom_values: %{}

  def build(record) do
    %__MODULE__{
      d4h_safety_report_id: record["id"],
      approved: record["approvedAt"] != nil,
      starts_at: Parse.optional_datetime(record["startsAt"]),
      description: blank_to_nil(record["description"]),
      cause: blank_to_nil(record["cause"]),
      measures: blank_to_nil(record["measures"]),
      address: blank_to_nil(Parse.address(record["address"])),
      coordinate: pin(Parse.coordinate(record["location"])),
      d4h_activity_id: activity_id(record["targetResource"]),
      d4h_category_id: id(record["category"]),
      d4h_severity_id: id(record["severity"]),
      custom_values: Parse.custom_values(record["customFieldValues"])
    }
  end

  # D4H refuses a null pin, so SAR Duty takes one off with 0,0 (#841 live test 9).
  defp pin({lat, lng}) when lat == 0 and lng == 0, do: nil
  defp pin(coordinate), do: coordinate

  defp activity_id(%{} = target) do
    case Parse.activity(target) do
      {:ok, id, _kind} -> id
      {:error, _reason} -> nil
    end
  end

  defp activity_id(_target), do: nil

  defp id(%{"id" => id}), do: id
  defp id(_resource), do: nil

  defp blank_to_nil(text) when text in [nil, ""], do: nil
  defp blank_to_nil(text), do: text
end
