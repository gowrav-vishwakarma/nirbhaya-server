defmodule SosBharatWeb.AdminSocket do
  @moduledoc "Admin realtime (`/admin-socket`), authenticated with an admin access token."
  use Phoenix.Socket

  channel "admin:sos", SosBharatWeb.AdminSosChannel

  @impl true
  def connect(%{"token" => token}, socket, _info) do
    with {:ok, id} <- SosBharat.Accounts.Tokens.verify_admin(token),
         %{status: "active"} = admin <- SosBharat.Admin.get_admin(id) do
      {:ok, assign(socket, :admin, admin)}
    else
      _ -> :error
    end
  end

  def connect(_, _, _), do: :error

  @impl true
  def id(socket), do: "admin_socket:#{socket.assigns.admin.id}"
end
