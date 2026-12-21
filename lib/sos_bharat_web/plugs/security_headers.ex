defmodule SosBharatWeb.Plugs.SecurityHeaders do
  @moduledoc "Security headers for an API that never serves HTML (except dev Swagger UI)."
  @behaviour Plug
  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("x-frame-options", "DENY")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("cross-origin-opener-policy", "same-origin")
    |> put_resp_header("permissions-policy", "camera=(), microphone=(), geolocation=()")
    |> put_resp_header("content-security-policy", csp(conn.request_path))
    |> put_resp_header("cache-control", "no-store")
  end

  # Swagger UI (dev only) loads its assets from a CDN.
  defp csp("/api/v1/docs" <> _),
    do:
      "default-src 'self' https://unpkg.com https://cdn.jsdelivr.net 'unsafe-inline'; img-src 'self' data: https:"

  defp csp(_), do: "default-src 'none'; frame-ancestors 'none'; img-src 'self'"
end
