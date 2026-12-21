defmodule SosBharatWeb.Admin.MeController do
  use SosBharatWeb, :controller
  alias SosBharat.Admin

  def show(conn, _), do: json(conn, Views.admin(admin(conn), Admin.permissions_of(admin(conn))))

  def update(conn, params) do
    with {:ok, a} <- Admin.update_me(admin(conn), params),
         do: json(conn, Views.admin(SosBharat.Repo.preload(a, :role), Admin.permissions_of(a)))
  end

  def password(conn, params) do
    with {:ok, _} <- Admin.change_password(admin(conn), params), do: no_content(conn)
  end

  def totp(conn, params) do
    with {:ok, result} <- Admin.totp(admin(conn), params), do: json(conn, result)
  end
end
