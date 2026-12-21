defmodule SosBharat.Geo.CellTest do
  use ExUnit.Case, async: true
  alias SosBharat.Geo.Cell

  test "encodes known geohash vectors" do
    # Wikipedia's example point.
    assert Cell.of(57.64911, 10.40744, 11) == "u4pruydqqvj"
    assert Cell.of(57.64911, 10.40744) == "u4pruy"
    assert Cell.of(0, 0, 1) == "s"
    assert Cell.of(-90, -180, 4) == "0000"
  end

  test "bounds round-trip" do
    {la_min, la_max, lo_min, lo_max} = Cell.bounds("u4pruy")
    assert la_min <= 57.64911 and 57.64911 <= la_max
    assert lo_min <= 10.40744 and 10.40744 <= lo_max
    assert Cell.bounds("u4a!") == :error
    refute Cell.valid?("")
  end

  test "neighbours: known vector, clockwise from north" do
    assert Cell.neighbours("dqcjqc") ==
             ~w(dqcjqf dqcjr4 dqcjr1 dqcjr0 dqcjqb dqcjq8 dqcjq9 dqcjqd)

    assert ["dqcjqc" | rest] = Cell.neighbourhood("dqcjqc")
    assert length(rest) == 8
  end

  test "longitude wraps at 180 and there is nothing beyond the poles" do
    east = Cell.of(0.001, 179.999)
    neighbours = Cell.neighbours(east)
    assert length(neighbours) == 8
    {_, _, lo_min, _} = Cell.bounds(Enum.at(neighbours, 2))
    assert lo_min == -180.0

    assert length(Cell.neighbours(Cell.of(89.9999, 10))) == 5
  end
end
