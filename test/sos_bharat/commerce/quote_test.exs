defmodule SosBharat.Commerce.QuoteTest do
  use ExUnit.Case, async: true
  alias SosBharat.Commerce.{Hours, Quote}

  describe "charge/3" do
    test "free" do
      assert Quote.charge(%{"type" => "free"}, 5_000, 100) == {:ok, 0}
    end

    test "flat, with free_above" do
      c = %{"type" => "flat", "flat_paise" => 2_000, "free_above_paise" => 30_000}
      assert Quote.charge(c, 1_500, 29_999) == {:ok, 2_000}
      assert Quote.charge(c, 1_500, 30_000) == {:ok, 0}
      # Unknown subtotal (price on request): free_above can't apply.
      assert Quote.charge(c, 1_500, nil) == {:ok, 2_000}
    end

    test "per_km rounds km up" do
      c = %{"type" => "per_km", "base_paise" => 1_000, "per_km_paise" => 500}
      assert Quote.charge(c, 0, 0) == {:ok, 1_000}
      assert Quote.charge(c, 1, 0) == {:ok, 1_500}
      assert Quote.charge(c, 1_000, 0) == {:ok, 1_500}
      assert Quote.charge(c, 1_001, 0) == {:ok, 2_000}
      assert Quote.charge(c, 2_400, 0) == {:ok, 2_500}
    end

    test "distance_slabs: first slab covering the distance; beyond the last is out of range" do
      c = %{
        "type" => "distance_slabs",
        "slabs" => [
          %{"upto_m" => 5_000, "paise" => 4_000},
          %{"upto_m" => 2_000, "paise" => 1_000}
        ]
      }

      assert Quote.charge(c, 0, 0) == {:ok, 1_000}
      assert Quote.charge(c, 2_000, 0) == {:ok, 1_000}
      assert Quote.charge(c, 2_001, 0) == {:ok, 4_000}
      assert Quote.charge(c, 5_000, 0) == {:ok, 4_000}
      assert Quote.charge(c, 5_001, 0) == {:error, :out_of_range}
      assert Quote.charge(Map.put(c, "free_above_paise", 50_000), 5_001, 60_000) == {:ok, 0}
    end

    test "preview" do
      c = %{"type" => "flat", "flat_paise" => 2_000, "free_above_paise" => 30_000}
      assert Quote.preview(c, 100) == %{charge_paise: 2_000, free_above_paise: 30_000}

      assert Quote.preview(
               %{"type" => "distance_slabs", "slabs" => [%{"upto_m" => 100, "paise" => 0}]},
               101
             ) ==
               nil
    end
  end

  describe "normalize/1" do
    test "valid maps are cleaned" do
      assert Quote.normalize(nil) == {:ok, %{"type" => "free"}}
      assert Quote.normalize(%{"type" => "free", "junk" => 1}) == {:ok, %{"type" => "free"}}

      assert Quote.normalize(%{
               "type" => "per_km",
               "per_km_paise" => 500,
               "free_above_paise" => 100
             }) ==
               {:ok,
                %{
                  "type" => "per_km",
                  "base_paise" => 0,
                  "per_km_paise" => 500,
                  "free_above_paise" => 100
                }}

      assert {:ok, %{"slabs" => [%{"upto_m" => 1_000}, %{"upto_m" => 3_000}]}} =
               Quote.normalize(%{
                 "type" => "distance_slabs",
                 "slabs" => [
                   %{"upto_m" => 3_000, "paise" => 10},
                   %{"upto_m" => 1_000, "paise" => 0}
                 ]
               })
    end

    test "invalid maps are refused" do
      assert {:error, _} = Quote.normalize(%{"type" => "magic"})
      assert {:error, _} = Quote.normalize(%{"type" => "flat"})
      assert {:error, _} = Quote.normalize(%{"type" => "flat", "flat_paise" => -1})
      assert {:error, _} = Quote.normalize(%{"type" => "flat", "flat_paise" => 1.5})
      assert {:error, _} = Quote.normalize(%{"type" => "distance_slabs", "slabs" => []})

      assert {:error, _} =
               Quote.normalize(%{
                 "type" => "distance_slabs",
                 "slabs" => [%{"upto_m" => 50, "paise" => 1}]
               })

      assert {:error, _} = Quote.normalize(%{"type" => "free", "free_above_paise" => "x"})
    end
  end

  describe "Hours" do
    # 2026-12-21 is a Monday. 04:00 UTC = 09:30 IST.
    @mon_0930_ist ~U[2026-12-21 04:00:00Z]

    test "open?" do
      assert Hours.open?(%{}, @mon_0930_ist)
      assert Hours.open?(%{"mon" => [["09:00", "21:00"]]}, @mon_0930_ist)
      refute Hours.open?(%{"mon" => [["10:00", "21:00"]]}, @mon_0930_ist)
      refute Hours.open?(%{"tue" => [["00:00", "24:00"]]}, @mon_0930_ist)
      assert Hours.open?(%{"mon" => [["06:00", "08:00"], ["09:30", "10:00"]]}, @mon_0930_ist)
      # End is exclusive.
      refute Hours.open?(%{"mon" => [["08:00", "09:30"]]}, @mon_0930_ist)
    end

    test "validate" do
      assert {:ok, %{"mon" => [["06:00", "08:00"], ["09:00", "24:00"]]}} =
               Hours.validate(%{"mon" => [["09:00", "24:00"], ["06:00", "08:00"]]})

      assert {:error, _} = Hours.validate(%{"monday" => []})
      assert {:error, _} = Hours.validate(%{"mon" => [["21:00", "09:00"]]})
      assert {:error, _} = Hours.validate(%{"mon" => [["9:00", "10:00"]]})
      assert {:error, _} = Hours.validate(%{"mon" => [["09:00", "25:00"]]})
      assert {:error, _} = Hours.validate(%{"mon" => List.duplicate(["09:00", "10:00"], 5)})
    end
  end
end
