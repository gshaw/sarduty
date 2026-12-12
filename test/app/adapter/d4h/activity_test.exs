defmodule App.Adapter.D4H.ActivityTest do
  use ExUnit.Case, async: true

  alias App.Adapter.D4H.Activity

  defp record(attrs) do
    Map.merge(
      %{
        "id" => 1234,
        "owner" => %{"id" => 55, "resourceType" => "Team"},
        "resourceType" => "Incident",
        "referenceDescription" => "Lost hiker",
        "tags" => [],
        "startsAt" => "2026-12-11T18:30:00.000Z",
        "endsAt" => "2026-12-11T22:45:00.000Z"
      },
      attrs
    )
  end

  test "an activity with an end time keeps it" do
    activity = %{} |> record() |> Activity.build()

    assert activity.started_at == ~U[2026-12-11 18:30:00Z]
    assert activity.finished_at == ~U[2026-12-11 22:45:00Z]
  end

  test "an activity D4H sends with no end time ends when it starts" do
    activity = %{"endsAt" => nil} |> record() |> Activity.build()

    assert activity.started_at == ~U[2026-12-11 18:30:00Z]
    assert activity.finished_at == ~U[2026-12-11 18:30:00Z]
  end

  test "an activity with no endsAt key ends when it starts" do
    activity = %{} |> record() |> Map.delete("endsAt") |> Activity.build()

    assert activity.finished_at == activity.started_at
  end
end
