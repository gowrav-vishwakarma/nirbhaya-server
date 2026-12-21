defmodule SosBharatWeb.Admin.AuthController do
  @moduledoc """
  Admin sign-in. The access token is returned in JSON; the refresh token lives only in an
  httpOnly, Secure, SameSite=Strict cookie scoped to /api/v1/admin/auth.
  """
  use SosBharatWeb, :controller
  alias SosBharat.Admin
  alias SosBharatWeb.Problem

  @cookie "sb_admin_refresh"
  @path "/api/v1/admin/auth"

  def login(conn, params) do
    with {:ok, s} <- Admin.login(params, ip(conn)), do: session(conn, s)
  end

  def refresh(conn, _) do
    conn = fetch_cookies(conn)

    with :ok <- check_origin(conn),
         {:ok, s} <- Admin.refresh(conn.cookies[@cookie]) do
      session(conn, s)
    else
      {:error, :bad_origin} -> Problem.send(conn, 403, "bad_origin")
      _ -> conn |> clear_cookie() |> Problem.send(401, "unauthorized", "Sign in again.")
    end
  end

  def logout(conn, _) do
    conn = fetch_cookies(conn)

    case check_origin(conn) do
      :ok ->
        Admin.logout(conn.cookies[@cookie])
        conn |> clear_cookie() |> no_content()

      {:error, :bad_origin} ->
        Problem.send(conn, 403, "bad_origin")
    end
  end

  def setup(conn, params) do
    with {:ok, _} <- Admin.complete_setup(params["token"], params["password"]),
         do: no_content(conn)
  end

  defp session(conn, s) do
    conn
    |> put_resp_cookie(@cookie, s.refresh_token,
      http_only: true,
      secure: secure?(conn),
      same_site: "Strict",
      path: @path,
      max_age: DateTime.diff(s.refresh_expires_at, DateTime.utc_now())
    )
    |> json(%{
      access_token: s.access_token,
      expires_in: s.expires_in,
      admin: Views.admin(s.admin),
      permissions: s.permissions
    })
  end

  defp clear_cookie(conn),
    do:
      delete_resp_cookie(conn, @cookie,
        path: @path,
        http_only: true,
        secure: secure?(conn),
        same_site: "Strict"
      )

  # Plain-http localhost in dev; everything else is https behind nginx.
  defp secure?(conn), do: not (conn.scheme == :http and conn.host in ["localhost", "127.0.0.1"])

  # Cookie-authenticated endpoints: if the browser sent an Origin, it must be an admin origin.
  defp check_origin(conn) do
    allowed = Application.get_env(:sos_bharat, :http, [])[:admin_origins] || []

    case get_req_header(conn, "origin") do
      [] -> :ok
      [origin] -> if origin in allowed, do: :ok, else: {:error, :bad_origin}
      _ -> {:error, :bad_origin}
    end
  end
end
