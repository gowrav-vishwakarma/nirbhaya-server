defmodule SosBharatWeb.TripController do
  @moduledoc "Safe trip (§9.5)."
  use SosBharatWeb, :controller
  alias SosBharat.Care.Trips

  # POST /trips {destination:{lat,lng,label}, expected_arrival_at, share_with:[contact_ids], lat?, lng?}
  def create(conn, params) do
    with {:ok, t} <- Trips.start(me(conn), params), do: created(conn, trip(t, me(conn)))
  end

  # GET /trips/current
  def current(conn, _) do
    case Trips.current(me(conn)) do
      nil -> json(conn, %{trip: nil})
      t -> json(conn, %{trip: trip(t, me(conn))})
    end
  end

  # GET /trips/shared: open trips my family shares with me
  def shared(conn, _) do
    json(conn, %{data: Enum.map(Trips.shared_with(me(conn)), &trip(&1, me(conn)))})
  end

  # GET /trips/:id (owner, or a shared contact while active)
  def show(conn, %{"id" => id}) do
    with {:ok, t} <- Trips.get_for(me(conn), int_id(id)), do: json(conn, trip(t, me(conn)))
  end

  # PUT /trips/:id/location {lat, lng}
  def location(conn, %{"id" => id} = params) do
    with {:ok, t} <- Trips.get_own(me(conn), int_id(id)),
         {:ok, t} <- Trips.update_location(t, params),
         do: json(conn, trip(t, me(conn)))
  end

  # POST /trips/:id/ok {extend_min?}
  def ok(conn, %{"id" => id} = params), do: own(conn, id, &Trips.ok(&1, params))
  def arrived(conn, %{"id" => id}), do: own(conn, id, &Trips.arrived/1)
  def cancel(conn, %{"id" => id}), do: own(conn, id, &Trips.cancel/1)

  # POST /trips/:id/sos {lat?, lng?, threat?}
  def sos(conn, %{"id" => id} = params) do
    with {:ok, t} <- Trips.get_own(me(conn), int_id(id)),
         {:ok, t, event} <- Trips.sos(t, me(conn), params) do
      json(conn, %{trip: trip(t, me(conn)), sos_event_id: event.id})
    end
  end

  defp own(conn, id, fun) do
    with {:ok, t} <- Trips.get_own(me(conn), int_id(id)),
         {:ok, t} <- fun.(t),
         do: json(conn, trip(t, me(conn)))
  end

  defp trip(t, viewer) do
    owner? = t.user_id == viewer.id

    %{
      id: t.id,
      status: t.status,
      destination: Map.put(SosBharat.Geo.to_map(t.destination), :label, t.destination_label),
      expected_arrival_at: t.expected_arrival_at,
      last_location: SosBharat.Geo.to_map(t.last_location),
      last_location_at: t.last_location_at,
      asked_at: t.asked_at,
      alerted_at: t.alerted_at,
      ended_at: t.ended_at,
      sos_event_id: t.sos_event_id,
      inserted_at: t.inserted_at
    }
    |> then(fn m ->
      if owner?,
        do: Map.put(m, :share_with, t.share_with_contact_ids),
        else: Map.put(m, :user, Views.user_card(t.user))
    end)
  end
end
