defmodule SosBharatWeb.Plugs.AdminAuth do
  @moduledoc "Bearer admin access token (separate audience and key). Assigns `current_admin`."
  @behaviour Plug
  import Plug.Conn
  alias SosBharat.Accounts.Tokens
  alias SosBharat.Admin
  alias SosBharatWeb.Problem

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, id} <- Tokens.verify_admin(token),
         %{status: "active"} = admin <- Admin.get_admin(id) do
      assign(conn, :current_admin, admin)
    else
      _ -> Problem.send(conn, 401, "unauthorized", "Missing or invalid admin token.")
    end
  end
end
