defmodule App.Adapter.D4H.Duty do
  alias App.Adapter.D4H.Parse

  defstruct d4h_duty_id: nil,
            d4h_member_id: nil,
            type: nil,
            starts_at: nil,
            ends_at: nil,
            note: nil,
            d4h_repeat_id: nil,
            updated_at: nil

  # A time on D4H's Duty page (#1267): off call, or on call for a member who starts off
  # call. Each day of a repeat is a duty of its own, whose parent is the first day's, on
  # the first day too. An old repeat can have no parent.
  def build(record) do
    %__MODULE__{
      d4h_duty_id: record["id"],
      d4h_member_id: Parse.member_id(record["member"] || %{}),
      type: if(record["type"] == "ON", do: :on, else: :off),
      starts_at: Parse.datetime(record["startsAt"]),
      ends_at: Parse.datetime(record["endsAt"]),
      note: note(record["notes"]),
      d4h_repeat_id: record["parent"]["id"],
      updated_at: record["updatedAt"] && Parse.datetime(record["updatedAt"])
    }
  end

  defp note(nil), do: nil

  defp note(text) do
    case String.trim(text) do
      "" -> nil
      note -> note
    end
  end
end
