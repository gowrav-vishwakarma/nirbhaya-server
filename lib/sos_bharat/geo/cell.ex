defmodule SosBharat.Geo.Cell do
  @moduledoc """
  Neighbourhood cells: standard geohashes (base32 `0123456789bcdefghjkmnpqrstuvwxyz`), the same
  values PostGIS computes with `ST_GeoHash(geo::geometry, 6)` for the `cell` columns.

  A precision-6 cell is about 1.2 km × 0.6 km. "My neighbourhood" is a cell plus its 8 neighbours.
  """

  @base32 ~c"0123456789bcdefghjkmnpqrstuvwxyz"
  @decode @base32 |> Enum.with_index() |> Map.new()
  @precision 6

  def precision, do: @precision

  @doc "Geohash of a point (default precision 6)."
  @spec of(number(), number(), pos_integer()) :: String.t()
  def of(lat, lng, precision \\ @precision)
      when lat >= -90 and lat <= 90 and lng >= -180 and lng <= 180 do
    encode(lat * 1.0, lng * 1.0, precision * 5, {-90.0, 90.0}, {-180.0, 180.0}, true, [])
    |> Enum.chunk_every(5)
    |> Enum.map(fn bits -> Enum.at(@base32, Enum.reduce(bits, 0, &(&2 * 2 + &1))) end)
    |> List.to_string()
  end

  @doc "Cell of a `%Geo.Point{}` (nil for nil)."
  def of_point(%Geo.Point{coordinates: {lng, lat}}), do: of(lat, lng)
  def of_point(_), do: nil

  defp encode(_lat, _lng, 0, _la, _lo, _even, acc), do: Enum.reverse(acc)

  # Even bits split longitude, odd bits latitude.
  defp encode(lat, lng, n, la, {lo_min, lo_max}, true, acc) do
    mid = (lo_min + lo_max) / 2

    if lng >= mid,
      do: encode(lat, lng, n - 1, la, {mid, lo_max}, false, [1 | acc]),
      else: encode(lat, lng, n - 1, la, {lo_min, mid}, false, [0 | acc])
  end

  defp encode(lat, lng, n, {la_min, la_max}, lo, false, acc) do
    mid = (la_min + la_max) / 2

    if lat >= mid,
      do: encode(lat, lng, n - 1, {mid, la_max}, lo, true, [1 | acc]),
      else: encode(lat, lng, n - 1, {la_min, mid}, lo, true, [0 | acc])
  end

  @doc "Bounds `{lat_min, lat_max, lng_min, lng_max}` of a geohash, or `:error`."
  def bounds(cell) when is_binary(cell) and cell != "" do
    chars = String.to_charlist(String.downcase(cell))

    if Enum.all?(chars, &Map.has_key?(@decode, &1)) do
      bits = for c <- chars, i <- 4..0//-1, do: Bitwise.band(Bitwise.bsr(@decode[c], i), 1)

      {la, lo, _} =
        Enum.reduce(bits, {{-90.0, 90.0}, {-180.0, 180.0}, true}, fn
          b, {la, {mn, mx}, true} -> {la, halve(mn, mx, b), false}
          b, {{mn, mx}, lo, false} -> {halve(mn, mx, b), lo, true}
        end)

      {elem(la, 0), elem(la, 1), elem(lo, 0), elem(lo, 1)}
    else
      :error
    end
  end

  def bounds(_), do: :error

  defp halve(mn, mx, 1), do: {(mn + mx) / 2, mx}
  defp halve(mn, mx, 0), do: {mn, (mn + mx) / 2}

  @doc "Is this a valid geohash?"
  def valid?(cell), do: bounds(cell) != :error

  @doc """
  The adjacent cells of the same precision, clockwise from north:
  n, ne, e, se, s, sw, w, nw. Longitude wraps at ±180°; there are no cells beyond the poles.
  """
  def neighbours(cell) do
    {la_min, la_max, lo_min, lo_max} = bounds(cell)
    {dlat, dlng} = {la_max - la_min, lo_max - lo_min}
    {clat, clng} = {(la_min + la_max) / 2, (lo_min + lo_max) / 2}
    precision = String.length(cell)

    for {dy, dx} <- [{1, 0}, {1, 1}, {0, 1}, {-1, 1}, {-1, 0}, {-1, -1}, {0, -1}, {1, -1}],
        lat = clat + dy * dlat,
        lat > -90 and lat < 90 do
      of(lat, wrap(clng + dx * dlng), precision)
    end
  end

  @doc "All cells of a precision that touch the box `radius_m` around a point."
  def within(lat, lng, radius_m, precision) do
    {la_min, la_max, lo_min, lo_max} = lat |> of(lng, precision) |> bounds()
    dlat = radius_m / 111_000
    dlng = dlat / max(:math.cos(lat * :math.pi() / 180), 0.01)

    for la <- steps(lat, dlat, la_max - la_min),
        lo <- steps(lng, dlng, lo_max - lo_min),
        la > -90 and la < 90,
        uniq: true,
        do: of(la, wrap(lo), precision)
  end

  # Points no more than a cell apart, both ends included.
  defp steps(mid, reach, size) do
    n = ceil(2 * reach / size)
    for i <- 0..n, do: mid - reach + 2 * reach * i / n
  end

  defp wrap(lng) when lng > 180, do: lng - 360
  defp wrap(lng) when lng < -180, do: lng + 360
  defp wrap(lng), do: lng

  @doc "The cell plus its neighbours (9 cells away from the poles)."
  def neighbourhood(cell), do: [String.downcase(cell) | neighbours(cell)]
end
