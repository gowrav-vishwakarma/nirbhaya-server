defmodule SosBharatWeb.AuthController do
  use SosBharatWeb, :controller
  alias SosBharat.Accounts

  def otp(conn, params) do
    with :ok <- Accounts.send_otp(params["phone"], ip(conn)), do: no_content(conn)
  end

  def verify(conn, params) do
    with {:ok, s} <- Accounts.verify_otp(params, ip(conn)) do
      json(conn, %{
        access_token: s.access_token,
        refresh_token: s.refresh_token,
        expires_in: s.expires_in,
        is_new_user: s.is_new_user,
        user: Views.user_private(s.user, Accounts.counts(s.user))
      })
    end
  end

  def refresh(conn, params) do
    with {:ok, s} <- Accounts.refresh(params["refresh_token"]) do
      json(conn, %{
        access_token: s.access_token,
        refresh_token: s.refresh_token,
        expires_in: s.expires_in,
        user: Views.user_private(s.user, Accounts.counts(s.user))
      })
    end
  end

  def logout(conn, _) do
    if did = conn.assigns.device_id, do: Accounts.logout(me(conn).id, did)
    SosBharat.AuditLog.record({:user, me(conn).id}, "auth.logout", nil, %{}, ip(conn))
    no_content(conn)
  end

  def logout_others(conn, _) do
    Accounts.logout_others(me(conn).id, conn.assigns.device_id || 0)
    SosBharat.AuditLog.record({:user, me(conn).id}, "auth.logout_others", nil, %{}, ip(conn))
    no_content(conn)
  end
end
