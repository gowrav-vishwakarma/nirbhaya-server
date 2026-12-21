defmodule SosBharatWeb.UserSocket do
  @moduledoc "App realtime. Connect with `?token=<access token>`; blocked users are refused."
  use Phoenix.Socket

  channel "user:*", SosBharatWeb.UserChannel
  channel "sos:*", SosBharatWeb.SosChannel
  channel "call:*", SosBharatWeb.CallChannel

  @impl true
  def connect(%{"token" => token}, socket, _connect_info) do
    with {:ok, %{user_id: uid}} <- SosBharat.Accounts.Tokens.verify_access(token),
         %{status: status} = user when status != "blocked" <- SosBharat.Accounts.get_user(uid) do
      {:ok, assign(socket, :user, user)}
    else
      _ -> :error
    end
  end

  def connect(_params, _socket, _info), do: :error

  # Lets admins (block) and logout disconnect every socket of a user.
  @impl true
  def id(socket), do: "user_socket:#{socket.assigns.user.id}"
end
