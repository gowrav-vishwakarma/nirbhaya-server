defmodule SosBharatWeb.Plugs.Auth do
  @moduledoc """
  Bearer access-token authentication for the app API. `optional: true` lets anonymous
  requests through (public endpoints that show extra data to signed-in users).
  Blocked users are rejected here (403 account_blocked).
  """
  @behaviour Plug
  import Plug.Conn
  alias SosBharat.Accounts
  alias SosBharat.Accounts.Tokens
  alias SosBharatWeb.Problem

  @impl true
  def init(opts), do: Keyword.get(opts, :optional, false)

  @impl true
  def call(conn, optional?) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, %{user_id: uid, device_id: did}} <- Tokens.verify_access(token),
         %Accounts.User{} = user <- Accounts.get_user(uid) do
      if user.status == "blocked" do
        Problem.send(conn, 403, "account_blocked", "This account is blocked.")
      else
        Logger.metadata(user_id: user.id)
        conn |> assign(:current_user, user) |> assign(:device_id, did)
      end
    else
      _ when optional? -> assign(conn, :current_user, nil)
      _ -> Problem.send(conn, 401, "unauthorized", "Missing or invalid access token.")
    end
  end
end
