defmodule SosBharatWeb.Plugs.WriteRateLimit do
  @moduledoc "General per-user limit on write requests (POST/PUT/PATCH/DELETE)."
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{method: m} = conn, _opts) when m in ["POST", "PUT", "PATCH", "DELETE"] do
    key =
      if u = conn.assigns[:current_user],
        do: "u#{u.id}",
        else: SosBharatWeb.Plugs.RemoteIp.ip_string(conn)

    case SosBharat.RateLimit.check(:writes_per_user, key) do
      :ok -> conn
      error -> SosBharatWeb.FallbackController.call(conn, error) |> Plug.Conn.halt()
    end
  end

  def call(conn, _opts), do: conn
end
