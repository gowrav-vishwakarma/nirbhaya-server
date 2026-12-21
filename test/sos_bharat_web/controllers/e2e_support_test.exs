defmodule SosBharatWeb.E2ESupportTest do
  @moduledoc "Test conveniences for the e2e stack: the dev OTP endpoint and RATE_LIMITS=off."
  use SosBharatWeb.ConnCase, async: false

  test "GET /dev/otp/:phone returns the last logged OTP", %{conn: conn} do
    :ok = SosBharat.Sms.Log.send_otp("+919999900001", "482913")

    assert %{"phone" => "+919999900001", "code" => "482913"} =
             conn |> get(~p"/api/v1/dev/otp/9999900001") |> json_response(200)

    conn |> get(~p"/api/v1/dev/otp/9999900009") |> problem(404)
    conn |> get(~p"/api/v1/dev/otp/12") |> problem(422)
  end

  test "RATE_LIMITS=off skips rate limits and daily quotas" do
    on_exit(fn -> Application.put_env(:sos_bharat, :rate_limits_enabled, true) end)
    Application.put_env(:sos_bharat, :rate_limits_enabled, false)

    for _ <- 1..20, do: assert(:ok = SosBharat.RateLimit.check(:admin_login, "e2e"))
    u = user()
    for _ <- 1..50, do: assert(:ok = SosBharat.Community.use_quota(u, :posts))
  end
end
