defmodule SosBharatWeb.AdminSosChannel do
  @moduledoc """
  Live SOS feed for the admin panel: event_created, event_updated, location, responder.
  A district/state-scoped admin only receives events inside their ranges (docs/moderation.md).
  """
  use Phoenix.Channel
  import Ecto.Query

  alias SosBharat.Moderation.Scope
  alias SosBharat.Repo
  alias SosBharat.Safety.SosEvent

  @events ~w(event_created event_updated location responder)
  intercept @events

  @impl true
  def join("admin:sos", _params, socket) do
    admin = socket.assigns.admin

    case SosBharat.Policy.authorize(:admin, admin, "sos.read") do
      :ok -> {:ok, assign(socket, ranges: Scope.ranges(admin), sos_place: %{})}
      _ -> {:error, %{reason: "forbidden"}}
    end
  end

  @impl true
  def handle_out(event, payload, %{assigns: %{ranges: :all}} = socket) do
    push(socket, event, payload)
    {:noreply, socket}
  end

  def handle_out(event, %{sos_event_id: id} = payload, socket) do
    {place, socket} = place_of(socket, id)
    if in_ranges?(place, socket.assigns.ranges), do: push(socket, event, payload)
    {:noreply, socket}
  end

  def handle_out(_event, _payload, socket), do: {:noreply, socket}

  # An SOS's district/state never changes, so each is looked up once per socket.
  defp place_of(socket, id) do
    case socket.assigns.sos_place do
      %{^id => place} ->
        {place, socket}

      cache ->
        place =
          Repo.one(from e in SosEvent, where: e.id == ^id, select: {e.district_code, e.state})

        {place, assign(socket, sos_place: Map.put(cache, id, place))}
    end
  end

  defp in_ranges?({code, state}, {codes, states}), do: code in codes or state in states
  defp in_ranges?(_, _), do: false
end
