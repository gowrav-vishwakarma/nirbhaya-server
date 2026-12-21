defmodule SosBharatWeb.Plugs.ProblemContentType do
  @moduledoc """
  Every JSON error body of this API is an RFC 9457 problem document. Errors rendered by
  Phoenix itself (no route, exceptions) go through `ErrorJSON` with a plain JSON content
  type; this fixes the header for them.
  """
  @behaviour Plug
  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    register_before_send(conn, fn conn ->
      with true <- conn.status >= 400,
           ["application/json" <> _] <- get_resp_header(conn, "content-type") do
        put_resp_header(conn, "content-type", "application/problem+json; charset=utf-8")
      else
        _ -> conn
      end
    end)
  end
end
