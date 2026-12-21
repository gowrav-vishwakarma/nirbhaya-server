defmodule SosBharatWeb.FallbackController do
  @moduledoc "Turns `{:error, _}` results from contexts into problem+json responses."
  use Phoenix.Controller, formats: [:json]
  alias SosBharatWeb.Problem

  def call(conn, {:error, %Ecto.Changeset{} = cs}) do
    Problem.send(conn, 422, "validation_failed", "The request has invalid fields.", errors(cs))
  end

  def call(conn, {:error, {:validation, errors}}),
    do: Problem.send(conn, 422, "validation_failed", "The request has invalid fields.", errors)

  def call(conn, {:error, {:unprocessable, code, detail}}),
    do: Problem.send(conn, 422, code, detail)

  def call(conn, {:error, {:unprocessable_with, code, detail, errors}}),
    do: Problem.send(conn, 422, code, detail, errors)

  # Business limits that aren't per-time rate limits (e.g. open orders per shop).
  def call(conn, {:error, {:limit, code, detail}}), do: Problem.send(conn, 429, code, detail)

  def call(conn, {:error, {:conflict, code, detail}}), do: Problem.send(conn, 409, code, detail)
  def call(conn, {:error, {:forbidden, code, detail}}), do: Problem.send(conn, 403, code, detail)

  def call(conn, {:error, :forbidden}),
    do: Problem.send(conn, 403, "forbidden", "You are not allowed to do this.")

  def call(conn, {:error, {:not_found, code, detail}}), do: Problem.send(conn, 404, code, detail)
  def call(conn, {:error, :not_found}), do: Problem.send(conn, 404, "not_found", "Not found.")
  def call(conn, nil), do: Problem.send(conn, 404, "not_found", "Not found.")

  def call(conn, {:error, :unauthorized}),
    do: Problem.send(conn, 401, "unauthorized", "Sign in again.")

  def call(conn, {:error, {:unauthorized, code}}),
    do: Problem.send(conn, 401, code, "Authentication failed.")

  def call(conn, {:error, :bad_cursor}),
    do: Problem.send(conn, 422, "bad_cursor", "The cursor is invalid.")

  def call(conn, {:error, {:rate_limited, retry_ms}}) do
    conn
    |> Plug.Conn.put_resp_header("retry-after", Integer.to_string(max(1, div(retry_ms, 1000))))
    |> Problem.send(429, "rate_limited", "Too many requests. Try again later.")
  end

  def call(conn, {:error, {:locked, retry_s}}) do
    conn
    |> Plug.Conn.put_resp_header("retry-after", Integer.to_string(max(1, retry_s)))
    |> Problem.send(429, "account_locked", "Too many failed sign-ins. Try again later.")
  end

  def call(conn, {:error, {:daily_limit, kind}}),
    do:
      Problem.send(
        conn,
        429,
        "daily_limit",
        "Daily #{kind} limit reached. It resets at midnight IST."
      )

  def call(conn, {:error, {:sms_failed, _}}),
    do: Problem.send(conn, 502, "sms_failed", "Could not send the SMS. Try again shortly.")

  def call(conn, {:error, other}) do
    require Logger
    Logger.error("unhandled error: #{inspect(other, limit: 5)}")
    Problem.send(conn, 500, "internal_error", "Something went wrong.")
  end

  defp to_string_safe(v) when is_binary(v) or is_number(v) or is_atom(v), do: to_string(v)
  defp to_string_safe(v), do: inspect(v)

  def errors(%Ecto.Changeset{} = cs) do
    Ecto.Changeset.traverse_errors(cs, fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        case Enum.find(opts, fn {k, _} -> Atom.to_string(k) == key end) do
          {_, v} -> to_string_safe(v)
          nil -> key
        end
      end)
    end)
  end
end
