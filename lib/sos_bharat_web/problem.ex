defmodule SosBharatWeb.Problem do
  @moduledoc "RFC 9457 `application/problem+json` responses: `{type, title, status, detail, code, errors}`."
  import Plug.Conn

  @titles %{
    400 => "Bad Request",
    401 => "Unauthorized",
    403 => "Forbidden",
    404 => "Not Found",
    409 => "Conflict",
    413 => "Payload Too Large",
    415 => "Unsupported Media Type",
    422 => "Unprocessable Content",
    423 => "Locked",
    428 => "Precondition Required",
    429 => "Too Many Requests",
    500 => "Internal Server Error",
    502 => "Bad Gateway",
    503 => "Service Unavailable"
  }

  def body(status, code, detail \\ nil, errors \\ nil) do
    %{
      type: "https://sosbharat.com/problems/#{code}",
      title: Map.get(@titles, status, "Error"),
      status: status,
      code: code,
      detail: detail
    }
    |> then(fn b -> if errors, do: Map.put(b, :errors, errors), else: b end)
  end

  def send(conn, status, code, detail \\ nil, errors \\ nil) do
    conn
    |> put_resp_content_type("application/problem+json")
    |> send_resp(status, Jason.encode!(body(status, code, detail, errors)))
    |> halt()
  end
end
