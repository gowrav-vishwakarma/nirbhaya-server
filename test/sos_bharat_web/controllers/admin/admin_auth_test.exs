defmodule SosBharatWeb.Admin.AuthTest do
  use SosBharatWeb.ConnCase, async: false

  @pw "correct horse battery"

  defp login(conn, email, pw, extra \\ %{}),
    do: post(conn, ~p"/api/v1/admin/auth/login", Map.merge(%{email: email, password: pw}, extra))

  defp cookie(conn), do: conn.resp_cookies["sb_admin_refresh"]

  test "login sets an httpOnly SameSite=Strict refresh cookie; refresh rotates; logout clears", %{
    conn: conn
  } do
    a = admin()
    c = login(conn, String.upcase(a.email), @pw)
    body = json_response(c, 200)
    assert body["access_token"]
    assert body["expires_in"] == 900
    assert "sos.read" in body["permissions"]
    refute Map.has_key?(body, "refresh_token")
    ck = cookie(c)
    assert ck.http_only
    assert ck.same_site == "Strict"
    assert ck.path == "/api/v1/admin/auth"

    c2 =
      conn |> put_req_cookie("sb_admin_refresh", ck.value) |> post(~p"/api/v1/admin/auth/refresh")

    assert json_response(c2, 200)["access_token"]
    new = cookie(c2).value
    assert new != ck.value

    # A second tab refreshing with the same cookie right away gets its own session.
    c_tab =
      conn |> put_req_cookie("sb_admin_refresh", ck.value) |> post(~p"/api/v1/admin/auth/refresh")

    assert json_response(c_tab, 200)["access_token"]

    # Reuse of the rotated cookie after the 30 s grace is refused and kills the family.
    import Ecto.Query

    from(t in SosBharat.Admin.RefreshToken, where: not is_nil(t.revoked_at))
    |> SosBharat.Repo.update_all(set: [revoked_at: DateTime.add(DateTime.utc_now(), -31)])

    conn
    |> put_req_cookie("sb_admin_refresh", ck.value)
    |> post(~p"/api/v1/admin/auth/refresh")
    |> problem(401)

    conn
    |> put_req_cookie("sb_admin_refresh", new)
    |> post(~p"/api/v1/admin/auth/refresh")
    |> problem(401)

    # Cross-site origin is refused.
    c3 = login(conn, a.email, @pw)

    conn
    |> put_req_header("origin", "https://evil.example")
    |> put_req_cookie("sb_admin_refresh", cookie(c3).value)
    |> post(~p"/api/v1/admin/auth/refresh")
    |> problem(403, "bad_origin")

    assert conn
           |> put_req_header("origin", "http://localhost:9100")
           |> put_req_cookie("sb_admin_refresh", cookie(c3).value)
           |> post(~p"/api/v1/admin/auth/logout")
           |> response(204)
  end

  test "wrong password → 401, lockout after 5 failures", %{conn: conn} do
    a = admin()
    for _ <- 1..5, do: login(conn, a.email, "wrong password!") |> problem(401)
    c = login(conn, a.email, @pw)
    assert c.status == 429
  end

  test "TOTP setup, confirm, login requires code", %{conn: conn} do
    a = admin()
    authed = admin_auth(conn, a)

    %{"secret" => secret32} =
      authed |> post(~p"/api/v1/admin/me/totp", %{action: "setup"}) |> json_response(200)

    secret = Base.decode32!(secret32, padding: false)

    authed
    |> post(~p"/api/v1/admin/me/totp", %{action: "confirm", code: "000000"})
    |> problem(422)

    assert authed
           |> post(~p"/api/v1/admin/me/totp", %{
             action: "confirm",
             code: NimbleTOTP.verification_code(secret)
           })
           |> json_response(200)

    body = login(conn, a.email, @pw) |> problem(401)
    assert body["code"] == "totp_required"

    assert login(conn, a.email, @pw, %{totp_code: NimbleTOTP.verification_code(secret)})
           |> json_response(200)
  end

  test "admin setup link sets the password once", %{conn: conn} do
    sup = admin()

    body =
      conn
      |> admin_auth(sup)
      |> post(~p"/api/v1/admin/admins", %{
        email: "new@test.local",
        name: "New",
        role_id: sup.role_id
      })
      |> json_response(201)

    token =
      body["setup_link"]
      |> URI.parse()
      |> Map.get(:fragment)
      |> String.split("token=")
      |> List.last()

    conn |> post(~p"/api/v1/admin/auth/setup", %{token: token, password: "short"}) |> problem(422)

    assert conn
           |> post(~p"/api/v1/admin/auth/setup", %{token: token, password: "a very long password"})
           |> response(204)

    conn
    |> post(~p"/api/v1/admin/auth/setup", %{token: token, password: "a very long password"})
    |> problem(404)

    assert login(conn, "new@test.local", "a very long password") |> json_response(200)
  end

  test "bootstrap admin gets a setup link and super_admin", %{conn: conn} do
    {:ok, a, link} = SosBharat.Admin.bootstrap_admin("root@test.local", "Root")
    assert a.role.name == "super_admin"
    token = link |> String.split("token=") |> List.last()

    assert conn
           |> post(~p"/api/v1/admin/auth/setup", %{token: token, password: "root password 123"})
           |> response(204)

    assert "admins.manage" in (login(conn, "root@test.local", "root password 123")
                               |> json_response(200)
                               |> Map.fetch!("permissions"))
  end

  test "admin endpoints need an admin token, not a user token", %{conn: conn} do
    conn |> get(~p"/api/v1/admin/me") |> problem(401)
    conn |> auth(user()) |> get(~p"/api/v1/admin/me") |> problem(401)

    assert %{"email" => _} =
             conn |> admin_auth(admin()) |> get(~p"/api/v1/admin/me") |> json_response(200)
  end
end
