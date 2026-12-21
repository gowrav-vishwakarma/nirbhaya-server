defmodule SosBharat.Geo do
  @moduledoc """
  Points are stored as `geography(Point,4326)`. The API uses `{lat, lng}`; PostGIS uses
  `(lng, lat)`. Everything converts through here.
  """

  @type latlng :: %{lat: float(), lng: float()}

  @spec point(number(), number()) :: Geo.Point.t()
  def point(lat, lng), do: %Geo.Point{coordinates: {lng * 1.0, lat * 1.0}, srid: 4326}

  @spec to_map(Geo.Point.t() | nil) :: latlng() | nil
  def to_map(%Geo.Point{coordinates: {lng, lat}}), do: %{lat: lat, lng: lng}
  def to_map(_), do: nil

  @doc "Validates and builds a point from params with `lat`/`lng` (strings or numbers)."
  @spec parse(map()) :: {:ok, Geo.Point.t()} | :none | :error
  def parse(params) when is_map(params) do
    case {fetch(params, "lat"), fetch(params, "lng")} do
      {nil, nil} -> :none
      {lat, lng} -> with {:ok, lat} <- num(lat), {:ok, lng} <- num(lng), do: build(lat, lng)
    end
  end

  defp build(lat, lng) when lat >= -90 and lat <= 90 and lng >= -180 and lng <= 180,
    do: {:ok, point(lat, lng)}

  defp build(_, _), do: :error

  defp fetch(params, "lat"), do: Map.get(params, "lat") || Map.get(params, :lat)
  defp fetch(params, "lng"), do: Map.get(params, "lng") || Map.get(params, :lng)

  @doc false
  def num(n) when is_number(n), do: {:ok, n * 1.0}

  def num(s) when is_binary(s) do
    case Float.parse(s) do
      {f, ""} -> {:ok, f}
      _ -> :error
    end
  end

  def num(_), do: :error

  @doc "Great-circle distance in metres (haversine), for small server-side calculations."
  @spec distance_m(Geo.Point.t(), Geo.Point.t()) :: float()
  def distance_m(%Geo.Point{coordinates: {lng1, lat1}}, %Geo.Point{coordinates: {lng2, lat2}}) do
    r = 6_371_000
    dlat = deg2rad(lat2 - lat1)
    dlng = deg2rad(lng2 - lng1)

    a =
      :math.sin(dlat / 2) ** 2 +
        :math.cos(deg2rad(lat1)) * :math.cos(deg2rad(lat2)) * :math.sin(dlng / 2) ** 2

    2 * r * :math.asin(:math.sqrt(a))
  end

  @doc "Initial bearing in degrees (0 = north) from the first point to the second."
  @spec bearing_deg(Geo.Point.t(), Geo.Point.t()) :: float()
  def bearing_deg(%Geo.Point{coordinates: {lng1, lat1}}, %Geo.Point{coordinates: {lng2, lat2}}) do
    {p1, p2, dl} = {deg2rad(lat1), deg2rad(lat2), deg2rad(lng2 - lng1)}
    y = :math.sin(dl) * :math.cos(p2)
    x = :math.cos(p1) * :math.sin(p2) - :math.sin(p1) * :math.cos(p2) * :math.cos(dl)
    deg = :math.atan2(y, x) * 180 / :math.pi()
    Float.round(:math.fmod(deg + 360, 360), 1)
  end

  defp deg2rad(d), do: d * :math.pi() / 180
end
