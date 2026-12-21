defmodule SosBharatWeb.Plugs.RemoteIp do
  @moduledoc """
  Behind nginx (`TRUST_PROXY=true`) the client address comes from `X-Real-IP` (set by our
  nginx config), falling back to the last `X-Forwarded-For` hop. Otherwise the socket peer.
  """
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    if Application.get_env(:sos_bharat, :http, [])[:trust_proxy] do
      header =
        List.first(Plug.Conn.get_req_header(conn, "x-real-ip")) ||
          conn
          |> Plug.Conn.get_req_header("x-forwarded-for")
          |> List.first("")
          |> String.split(",")
          |> List.last()

      case header && :inet.parse_address(String.to_charlist(String.trim(header))) do
        {:ok, ip} -> %{conn | remote_ip: ip}
        _ -> conn
      end
    else
      conn
    end
  end

  def ip_string(conn), do: conn.remote_ip |> :inet.ntoa() |> to_string()
end
