defmodule SosBharatWeb.UserChannel do
  @moduledoc "Personal events: sos_alert, alert_update, contact_request, call_incoming, call_update, notification."
  use Phoenix.Channel
  alias SosBharat.Policy

  @impl true
  def join("user:" <> id, _params, socket) do
    case Integer.parse(id) do
      {uid, ""} ->
        case Policy.authorize(:join_user_channel, socket.assigns.user, uid) do
          :ok -> {:ok, socket}
          _ -> {:error, %{reason: "forbidden"}}
        end

      _ ->
        {:error, %{reason: "forbidden"}}
    end
  end
end
