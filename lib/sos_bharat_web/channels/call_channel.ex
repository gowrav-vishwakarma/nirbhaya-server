defmodule SosBharatWeb.CallChannel do
  @moduledoc "`call:<id>`: WebRTC signalling relay between the caller and the callee."
  use Phoenix.Channel
  alias SosBharat.{Media, Policy}

  # peer_joined: the callee answers with it when the caller arrives second.
  # media: %{"video" => bool}, camera switched on or off during the call.
  @relayed ~w(offer answer ice hangup peer_joined media)
  @max_payload 16_000

  @impl true
  def join("call:" <> id, _params, socket) do
    with {cid, ""} <- Integer.parse(id),
         %{} = call <- Media.get_call(cid),
         :ok <- Policy.authorize(:join_call, socket.assigns.user, call),
         true <- call.status in ["ringing", "active"] do
      send(self(), :after_join)
      {:ok, Media.call_payload(call), assign(socket, :call_id, call.id)}
    else
      _ -> {:error, %{reason: "forbidden"}}
    end
  end

  @impl true
  def handle_info(:after_join, socket) do
    broadcast_from!(socket, "peer_joined", %{user_id: socket.assigns.user.id})
    {:noreply, socket}
  end

  @impl true
  def handle_in(event, payload, socket) when event in @relayed and is_map(payload) do
    if byte_size(Jason.encode!(payload)) <= @max_payload do
      broadcast_from!(socket, event, Map.put(payload, "from", socket.assigns.user.id))
      {:reply, :ok, socket}
    else
      {:reply, {:error, %{reason: "too_large"}}, socket}
    end
  end

  def handle_in(_event, _payload, socket),
    do: {:reply, {:error, %{reason: "unknown_event"}}, socket}
end
