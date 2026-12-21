defmodule SosBharat.PhoneGeoTest do
  use ExUnit.Case, async: true
  alias SosBharat.{Geo, Phone}

  test "normalises Indian numbers to E.164" do
    for input <- ["9876543210", "09876543210", "919876543210", "+91 98765-43210", "+919876543210"] do
      assert Phone.normalize(input) == {:ok, "+919876543210"}
    end
  end

  test "rejects invalid numbers" do
    for input <- ["12345", "5876543210", "abc", nil, "+91123", "98765432101234"] do
      assert Phone.normalize(input) == :error
    end
  end

  test "accepts other countries with +" do
    assert Phone.normalize("+14155550100") == {:ok, "+14155550100"}
  end

  test "masks phones for logs" do
    assert Phone.mask("+919876543210") == "+91******3210"
    assert Phone.mask("+14155550100") == "********0100"
    assert Phone.mask(nil) == "****"
  end

  test "geo parse and helpers" do
    assert {:ok, %Elixir.Geo.Point{coordinates: {75.7, 26.9}}} =
             Geo.parse(%{"lat" => "26.9", "lng" => 75.7})

    assert Geo.parse(%{}) == :none
    assert Geo.parse(%{"lat" => 91, "lng" => 0}) == :error
    a = Geo.point(26.9124, 75.7873)
    b = Geo.point(26.9214, 75.7873)
    assert_in_delta Geo.distance_m(a, b), 1000, 10
    assert_in_delta Geo.bearing_deg(a, b), 0.0, 0.5
    assert Geo.to_map(a) == %{lat: 26.9124, lng: 75.7873}
  end
end
