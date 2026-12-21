defmodule SosBharatWeb.SosChannel do
  @moduledoc """
  `sos:<id>`: live status, location, counts and responders of one SOS. The owner and the
  people alerted (and the owner's contacts) may join. The owner pushes `location`; a
  responder pushes `responder_location`. Presence shows who is watching.
  """
  use Phoenix.Channel
  alias SosBharat.{Policy, RateLimit}
  alias SosBharat.Safety.Sos
  alias SosBharatWeb.Presence

  @impl true
  def join("sos:" <> id, _params, socket) do
    user = socket.assigns.user

    with %{} = event <- Sos.get(id),
         :ok <- Policy.authorize(:view_sos, user, event) do
      send(self(), :after_join)

      {:ok,
       %{
         status: event.status,
         location: SosBharat.Geo.to_map(event.geo),
         counts: %{informed: event.informed_count, accepted: event.accepted_count}
       }, assign(socket, :sos_event_id, event.id)}
    else
      _ -> {:error, %{reason: "forbidden"}}
    end
  end

  @impl true
  def handle_info(:after_join, socket) do
    user = socket.assigns.user

    {:ok, _} =
      Presence.track(socket, to_string(user.id), %{
        name: SosBharat.Accounts.User.first_name(user),
        sos_id: SosBharat.Accounts.SosId.format(user.sos_id),
        online_at: System.system_time(:second)
      })

    push(socket, "presence_state", Presence.list(socket))
    {:noreply, socket}
  end

  @impl true
  def handle_in("location", params, socket) when is_map(params) do
    with :ok <- throttle(socket),
         event when not is_nil(event) <- Sos.get(socket.assigns.sos_event_id),
         :ok <- Policy.authorize(:manage_sos, socket.assigns.user, event),
         {:ok, result} <- Sos.record_location(event, params) do
      {:reply, {:ok, %{result: result}}, socket}
    else
      error -> {:reply, {:error, %{reason: reason(error)}}, socket}
    end
  end

  def handle_in("responder_location", params, socket) when is_map(params) do
    with :ok <- throttle(socket),
         event when not is_nil(event) <- Sos.get(socket.assigns.sos_event_id),
         :ok <- Policy.authorize(:responder_location, socket.assigns.user, event),
         :ok <- Sos.responder_location(event, socket.assigns.user.id, params) do
      {:reply, :ok, socket}
    else
      error -> {:reply, {:error, %{reason: reason(error)}}, socket}
    end
  end

  def handle_in(_event, _params, socket),
    do: {:reply, {:error, %{reason: "unknown_event"}}, socket}

  # At most 2 messages a second per user and event (the server stores 1 per 3 s anyway).
  defp throttle(socket) do
    case RateLimit.hit(
           "sos_ch:#{socket.assigns.sos_event_id}:#{socket.assigns.user.id}",
           1_000,
           2
         ) do
      {:allow, _} -> :ok
      {:deny, _} -> {:error, :rate_limited}
    end
  end

  defp reason({:error, :forbidden}), do: "forbidden"
  defp reason({:error, :not_found}), do: "forbidden"
  defp reason({:error, :rate_limited}), do: "rate_limited"
  defp reason({:error, {:conflict, code, _}}), do: code
  defp reason({:error, {:validation, _}}), do: "invalid"
  defp reason(_), do: "error"
end
