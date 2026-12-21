defmodule SosBharatWeb.AdminSosChannel do
  @moduledoc "Live SOS feed for the admin panel: event_created, event_updated, location, responder."
  use Phoenix.Channel

  @impl true
  def join("admin:sos", _params, socket) do
    case SosBharat.Policy.authorize(:admin, socket.assigns.admin, "sos.read") do
      :ok -> {:ok, socket}
      _ -> {:error, %{reason: "forbidden"}}
    end
  end
end
