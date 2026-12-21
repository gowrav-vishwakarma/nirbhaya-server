defmodule SosBharat.Commerce.Quote do
  @moduledoc """
  Delivery charge rules (docs/api.md §5.2). Pure functions; money is integer paise.

  `delivery_charge` map:
    * `%{"type" => "free"}`
    * `%{"type" => "flat", "flat_paise" => 2000}`
    * `%{"type" => "per_km", "base_paise" => 1000, "per_km_paise" => 500}`: base + ceil(km) × per_km
    * `%{"type" => "distance_slabs", "slabs" => [%{"upto_m" => 2000, "paise" => 0}, ...]}`:
      the first slab (by `upto_m`) that covers the distance; beyond the last slab → out of range
    * any type may add `"free_above_paise"`: subtotal ≥ it → free delivery
  """

  @types ~w(free flat per_km distance_slabs)
  @max_paise 10_000_000

  @doc "Delivery charge for `distance_m` and `subtotal` (nil = price unknown). `{:ok, paise}` or `{:error, :out_of_range}`."
  def charge(%{"type" => type} = c, distance_m, subtotal) when is_number(distance_m) do
    if free_above?(c, subtotal), do: {:ok, 0}, else: base_charge(type, c, distance_m)
  end

  def charge(_c, _distance, _subtotal), do: {:ok, 0}

  defp free_above?(%{"free_above_paise" => f}, subtotal)
       when is_integer(f) and f > 0 and is_integer(subtotal),
       do: subtotal >= f

  defp free_above?(_, _), do: false

  defp base_charge("free", _c, _d), do: {:ok, 0}
  defp base_charge("flat", c, _d), do: {:ok, int(c["flat_paise"])}

  defp base_charge("per_km", c, d) do
    km = d |> Kernel./(1000) |> Float.ceil() |> trunc()
    {:ok, int(c["base_paise"]) + km * int(c["per_km_paise"])}
  end

  defp base_charge("distance_slabs", c, d) do
    (c["slabs"] || [])
    |> Enum.sort_by(& &1["upto_m"])
    |> Enum.find(&(&1["upto_m"] >= d))
    |> case do
      nil -> {:error, :out_of_range}
      slab -> {:ok, int(slab["paise"])}
    end
  end

  defp base_charge(_, _c, _d), do: {:ok, 0}

  defp int(n) when is_integer(n), do: n
  defp int(_), do: 0

  @doc "Validates and normalises a delivery_charge map from the client. `{:ok, map}` or `{:error, message}`."
  def normalize(nil), do: {:ok, %{"type" => "free"}}

  def normalize(%{"type" => type} = c) when type in @types do
    with {:ok, base} <- normalize_type(type, c),
         {:ok, free_above} <- optional_paise(c["free_above_paise"], "free_above_paise") do
      {:ok, if(free_above, do: Map.put(base, "free_above_paise", free_above), else: base)}
    end
  end

  def normalize(_), do: {:error, "type must be one of #{Enum.join(@types, ", ")}"}

  defp normalize_type("free", _c), do: {:ok, %{"type" => "free"}}

  defp normalize_type("flat", c) do
    with {:ok, p} <- paise(c["flat_paise"], "flat_paise"),
         do: {:ok, %{"type" => "flat", "flat_paise" => p}}
  end

  defp normalize_type("per_km", c) do
    with {:ok, base} <- paise(c["base_paise"] || 0, "base_paise"),
         {:ok, per_km} <- paise(c["per_km_paise"], "per_km_paise") do
      {:ok, %{"type" => "per_km", "base_paise" => base, "per_km_paise" => per_km}}
    end
  end

  defp normalize_type("distance_slabs", c) do
    slabs = c["slabs"]

    valid? =
      is_list(slabs) and slabs != [] and length(slabs) <= 10 and
        Enum.all?(slabs, fn
          %{"upto_m" => u, "paise" => p} ->
            is_integer(u) and u >= 100 and u <= 20_000 and is_integer(p) and p >= 0 and
              p <= @max_paise

          _ ->
            false
        end)

    if valid? do
      slabs =
        slabs |> Enum.map(&Map.take(&1, ["upto_m", "paise"])) |> Enum.sort_by(& &1["upto_m"])

      {:ok, %{"type" => "distance_slabs", "slabs" => slabs}}
    else
      {:error, "slabs must be 1-10 items of {upto_m: 100..20000, paise: ≥ 0}"}
    end
  end

  defp paise(n, _f) when is_integer(n) and n >= 0 and n <= @max_paise, do: {:ok, n}
  defp paise(_, f), do: {:error, "#{f} must be a whole number of paise ≥ 0"}

  defp optional_paise(nil, _f), do: {:ok, nil}
  defp optional_paise(n, f), do: paise(n, f)

  @doc "Human preview for shop cards: `%{charge_paise, free_above_paise}` at `distance_m`, or nil when out of range."
  def preview(c, distance_m) do
    case charge(c, distance_m, nil) do
      {:ok, p} -> %{charge_paise: p, free_above_paise: c["free_above_paise"]}
      {:error, _} -> nil
    end
  end
end
