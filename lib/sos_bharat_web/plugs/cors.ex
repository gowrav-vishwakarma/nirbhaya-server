defmodule SosBharatWeb.Plugs.Cors do
  @moduledoc """
  CORS allow-list. App web origins (`CORS_ORIGINS`, plus localhost in dev) get bearer-token CORS
  without credentials. Admin origins (`ADMIN_ORIGINS`) additionally get
  `Access-Control-Allow-Credentials` so the httpOnly refresh cookie works. Everything else gets
  no CORS headers.
  """
  @behaviour Plug
  import Plug.Conn

  @headers "authorization, content-type, idempotency-key, if-none-match, x-request-id"
  @expose "x-request-id, etag, retry-after"

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    case get_req_header(conn, "origin") do
      [origin] -> handle(conn, origin, classify(origin))
      _ -> conn
    end
  end

  defp classify(origin) do
    http = Application.get_env(:sos_bharat, :http, [])

    cond do
      origin in (http[:admin_origins] || []) -> :admin
      origin in (http[:cors_origins] || []) -> :app
      dev?() and String.match?(origin, ~r{^https?://(localhost|127\.0\.0\.1)(:\d+)?$}) -> :app
      true -> :deny
    end
  end

  defp dev?, do: Application.get_env(:sos_bharat, :dev_routes, false)

  defp handle(conn, _origin, :deny), do: conn

  defp handle(conn, origin, kind) do
    conn =
      conn
      |> put_resp_header("access-control-allow-origin", origin)
      |> put_resp_header("vary", "origin")
      |> put_resp_header("access-control-expose-headers", @expose)

    conn =
      if kind == :admin,
        do: put_resp_header(conn, "access-control-allow-credentials", "true"),
        else: conn

    if conn.method == "OPTIONS" do
      conn
      |> put_resp_header("access-control-allow-methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS")
      |> put_resp_header("access-control-allow-headers", @headers)
      |> put_resp_header("access-control-max-age", "600")
      |> send_resp(204, "")
      |> halt()
    else
      conn
    end
  end
end
