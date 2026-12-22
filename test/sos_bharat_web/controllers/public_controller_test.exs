defmodule SosBharatWeb.PublicControllerTest do
  use SosBharatWeb.ConnCase, async: false

  test "health", %{conn: conn} do
    assert conn |> get("/health/live") |> response(200)
    assert %{"status" => "ok"} = conn |> get("/health/ready") |> json_response(200)
  end

  test "config with ETag and 304", %{conn: conn} do
    c = get(conn, ~p"/api/v1/config")
    body = json_response(c, 200)
    assert body["sos"]["cancel_seconds"]
    assert body["media"]["livekit_url"]
    assert body["server_time"]
    [etag] = get_resp_header(c, "etag")

    assert conn
           |> put_req_header("if-none-match", etag)
           |> get(~p"/api/v1/config")
           |> response(304)
  end

  test "config has the web push settings from the environment; admin can change them", %{
    conn: conn
  } do
    before = Application.fetch_env!(:sos_bharat, :public)
    on_exit(fn -> Application.put_env(:sos_bharat, :public, before) end)

    firebase = %{
      "apiKey" => "k",
      "appId" => "1:2:web:3",
      "messagingSenderId" => "2",
      "projectId" => "p"
    }

    Application.put_env(
      :sos_bharat,
      :public,
      Keyword.merge(before, web_push_vapid_key: "env-key", web_push_firebase: firebase)
    )

    web_push = fn ->
      conn |> get(~p"/api/v1/config") |> json_response(200) |> Map.fetch!("web_push")
    end

    assert web_push.() == %{"vapid_public_key" => "env-key", "firebase_web" => firebase}

    SosBharat.Settings.put("web_push.vapid_public_key", "admin-key")
    assert web_push.()["vapid_public_key"] == "admin-key"
  end

  test "security headers and request id", %{conn: conn} do
    c = get(conn, ~p"/api/v1/config")
    assert get_resp_header(c, "x-content-type-options") == ["nosniff"]
    assert [_] = get_resp_header(c, "x-request-id")
  end

  test "CORS: admin origin gets credentials, unknown origin gets nothing", %{conn: conn} do
    c =
      conn
      |> put_req_header("origin", "http://localhost:9100")
      |> options("/api/v1/admin/auth/login")

    assert c.status == 204
    assert get_resp_header(c, "access-control-allow-credentials") == ["true"]
    c = conn |> put_req_header("origin", "https://evil.example") |> get(~p"/api/v1/config")
    assert get_resp_header(c, "access-control-allow-origin") == []
  end

  test "business categories, trust stats, openapi, places search", %{conn: conn} do
    assert conn |> get(~p"/api/v1/business-categories") |> json_response(200)
    assert %{"users" => _} = conn |> get(~p"/api/v1/stats/trust") |> json_response(200)

    assert %{"openapi" => _, "paths" => paths} =
             conn |> get("/api/v1/openapi.json") |> json_response(200)

    assert Map.has_key?(paths, "/api/v1/sos-events")

    for p <- ~w(/api/v1/search/nearby /api/v1/search/suggest /api/v1/me/trusted-by
                /api/v1/me/last-location /api/v1/sos-events/{id}/owner-ok
                /api/v1/sos-events/{id}/need-help /api/v1/admin/search-synonyms),
        do: assert(Map.has_key?(paths, p), "#{p} missing from openapi")

    assert %{"data" => []} =
             conn |> get(~p"/api/v1/places/search", %{q: "302001"}) |> json_response(200)
  end

  test "unknown route is problem+json 404", %{conn: conn} do
    conn |> get("/api/v1/nope") |> problem(404)
  end

  test "news list, detail, translations", %{conn: conn} do
    {:ok, n} =
      SosBharat.News.create(%{
        "title" => "Safety tips",
        "body" => "Stay safe",
        "categories" => ["safety"],
        "is_indian" => true
      })

    {:ok, _} = SosBharat.News.put_translation(n, "hi", %{"title" => "सुरक्षा", "body" => "सुरक्षित रहें"})

    assert [%{"title" => "Safety tips"}] =
             conn |> get(~p"/api/v1/news") |> json_response(200) |> Map.fetch!("data")

    assert [%{"title" => "सुरक्षा"}] =
             conn
             |> get(~p"/api/v1/news", %{lang: "hi"})
             |> json_response(200)
             |> Map.fetch!("data")

    assert %{"id" => _} = conn |> get(~p"/api/v1/news/#{n.id}") |> json_response(200)
    assert conn |> get(~p"/api/v1/news/categories") |> json_response(200)
    conn |> get(~p"/api/v1/news", %{cursor: "garbage"}) |> problem(422)
    # Readable, but its date is not a date.
    broken = SosBharat.Pagination.encode(["yesterday", 1])
    conn |> get(~p"/api/v1/news", %{cursor: broken}) |> problem(422, "bad_cursor")
  end

  test "rewards: leaderboard and suggestions (max 5)", %{conn: conn} do
    u = user()
    c = auth(conn, u)

    assert %{"data" => _, "me" => _} =
             c |> get(~p"/api/v1/leaderboard", %{scope: "city"}) |> json_response(200)

    for i <- 1..5,
        do:
          c
          |> post(~p"/api/v1/suggestions", %{topic: "app_feature", body: "idea #{i}"})
          |> json_response(201)

    c |> post(~p"/api/v1/suggestions", %{topic: "app_feature", body: "one more"}) |> problem(422)
    assert [_ | _] = c |> get(~p"/api/v1/suggestions") |> json_response(200) |> Map.fetch!("data")
  end
end
