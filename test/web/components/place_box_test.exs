defmodule Web.Components.PlaceBoxTest do
  use ExUnit.Case, async: true

  alias Web.Components.PlaceBox

  defp keep(place, pinned),
    do: PlaceBox.keep_pin(%{"place" => place, "pinned" => pinned, "coordinate" => "49.1,-122.8"})

  test "the pin stays with its own address, whatever the line breaks" do
    kept = %{"place" => "Hall, Surrey", "coordinate" => "49.1,-122.8"}
    assert keep("Hall, Surrey", "Hall, Surrey") == kept
    assert keep("Hall, Surrey", "Hall,\r\n Surrey ") == kept
    assert %{"coordinate" => "49.1,-122.8"} = keep(nil, "")
  end

  test "another address drops it, one with only a gate added too" do
    assert %{"coordinate" => ""} = keep("Bear Creek Park", "Hall, Surrey")
    assert %{"coordinate" => ""} = keep("Hall, Surrey, Gate 2", "Hall, Surrey")
    assert %{"coordinate" => ""} = keep("Hall, Surrey", "")
    assert %{"coordinate" => ""} = keep("101 22 Street", "10 122 Street")
  end

  test "params from no place box are left alone" do
    params = %{"place" => "Hall", "coordinate" => "49.1,-122.8"}
    assert PlaceBox.keep_pin(params) == params
  end

  test "a form can name its address field" do
    params = %{"address" => "Ridge", "pinned" => "Hall", "coordinate" => "49.1,-122.8"}
    assert PlaceBox.keep_pin(params, "address") == %{"address" => "Ridge", "coordinate" => ""}
  end
end
