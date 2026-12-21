defmodule SosBharatWeb.AuthControllerTest do
  use SosBharatWeb.ConnCase, async: false

  @device %{"device_uid" => "dev-ctrl-1", "platform" => "ios", "app_version" => "3.0.0"}

  defp login(conn, phone) do
    parent = self()

    expect(SosBharat.SmsMock, :send_otp, fn _p, code ->
      send(parent, {:code, code})
      :ok
    end)

    assert conn |> post(~p"/api/v1/auth/otp", %{phone: phone, device_uid: "x"}) |> response(204)
    assert_received {:code, code}
    post(conn, ~p"/api/v1/auth/verify", %{phone: phone, code: code, device: @device})
  end

  test "otp → verify → me → refresh → logout", %{conn: conn} do
    phone = unique_phone()
    body = conn |> login(phone) |> json_response(200)
    assert body["is_new_user"]
    assert body["expires_in"] == 900
    assert body["user"]["phone"] == phone
    assert body["user"]["profile_complete"] in [true, false]

    authed = put_req_header(conn, "authorization", "Bearer " <> body["access_token"])
    assert %{"id" => _, "phone" => ^phone} = authed |> get(~p"/api/v1/me") |> json_response(200)

    r =
      conn
      |> post(~p"/api/v1/auth/refresh", %{refresh_token: body["refresh_token"]})
      |> json_response(200)

    assert r["refresh_token"] != body["refresh_token"]

    # Reusing the rotated token after the 30 s grace window is refused.
    import Ecto.Query

    from(t in SosBharat.Accounts.RefreshToken, where: not is_nil(t.revoked_at))
    |> SosBharat.Repo.update_all(set: [revoked_at: DateTime.add(DateTime.utc_now(), -31)])

    conn
    |> post(~p"/api/v1/auth/refresh", %{refresh_token: body["refresh_token"]})
    |> problem(401)

    authed2 = put_req_header(conn, "authorization", "Bearer " <> r["access_token"])
    assert authed2 |> post(~p"/api/v1/auth/logout") |> response(204)
  end

  test "bad code is 422 problem+json", %{conn: conn} do
    phone = unique_phone()
    assert conn |> post(~p"/api/v1/auth/otp", %{phone: phone}) |> response(204)

    conn
    |> post(~p"/api/v1/auth/verify", %{phone: phone, code: "000000", device: @device})
    |> problem(422)
  end

  test "invalid phone is 422", %{conn: conn} do
    body = conn |> post(~p"/api/v1/auth/otp", %{phone: "12"}) |> problem(422)
    assert body["errors"]["phone"]
  end

  test "rate limited OTP sends return 429 with retry-after", %{conn: conn} do
    phone = unique_phone()

    for _ <- 1..3,
        do: assert(conn |> post(~p"/api/v1/auth/otp", %{phone: phone}) |> response(204))

    c = post(conn, ~p"/api/v1/auth/otp", %{phone: phone})
    problem(c, 429, "rate_limited")
    assert [_] = get_resp_header(c, "retry-after")
  end

  test "blocked user is 403 at sign-in and with an existing token", %{conn: conn} do
    u = user()
    token = token(u)
    Repo.update!(Ecto.Changeset.change(u, status: "blocked"))
    conn |> login(u.phone) |> problem(403, "account_blocked")

    conn
    |> put_req_header("authorization", "Bearer " <> token)
    |> get(~p"/api/v1/me")
    |> problem(403, "account_blocked")
  end

  test "protected routes need a valid token", %{conn: conn} do
    conn |> get(~p"/api/v1/me") |> problem(401)
    conn |> put_req_header("authorization", "Bearer junk") |> get(~p"/api/v1/me") |> problem(401)
    admin_token = admin_token(admin())

    conn
    |> put_req_header("authorization", "Bearer " <> admin_token)
    |> get(~p"/api/v1/me")
    |> problem(401)
  end
end
