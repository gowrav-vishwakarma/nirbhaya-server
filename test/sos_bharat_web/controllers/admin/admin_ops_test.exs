defmodule SosBharatWeb.Admin.OpsTest do
  use SosBharatWeb.ConnCase, async: false

  setup %{conn: conn} do
    %{sup: admin_auth(conn, admin()), conn: conn}
  end

  test "permissions are enforced per endpoint", %{conn: conn} do
    reader = admin_auth(conn, admin(["news.read"]))
    reader |> get(~p"/api/v1/admin/users") |> problem(403)
    reader |> get(~p"/api/v1/admin/sos-events") |> problem(403)
    reader |> post(~p"/api/v1/admin/news", %{title: "x", body: "y"}) |> problem(403)
    reader |> get(~p"/api/v1/admin/audit-log") |> problem(403)
    assert reader |> get(~p"/api/v1/admin/news") |> json_response(200)
  end

  test "users: list, detail, block revokes sessions, unblock", %{sup: sup, conn: conn} do
    u = user(name: "Ravi")
    utoken = token(u)

    assert [_ | _] =
             sup
             |> get(~p"/api/v1/admin/users", %{q: "Ravi"})
             |> json_response(200)
             |> Map.fetch!("data")

    d = sup |> get(~p"/api/v1/admin/users/#{u.id}") |> json_response(200)
    assert d["user"]["id"] == u.id

    assert %{"status" => "blocked"} =
             sup
             |> post(~p"/api/v1/admin/users/#{u.id}/block", %{reason: "abuse"})
             |> json_response(200)

    conn
    |> put_req_header("authorization", "Bearer " <> utoken)
    |> get(~p"/api/v1/me")
    |> problem(403)

    assert %{"status" => "active"} =
             sup |> post(~p"/api/v1/admin/users/#{u.id}/unblock") |> json_response(200)

    assert %{"is_ambassador" => true} =
             sup
             |> patch(~p"/api/v1/admin/users/#{u.id}", %{is_ambassador: true})
             |> json_response(200)

    assert sup |> delete(~p"/api/v1/admin/users/#{u.id}", %{reason: "request"}) |> response(202)
    assert_enqueued(worker: SosBharat.Accounts.Workers.PurgeDeletedUsers)
  end

  test "SOS detail: a responder's card is the user, not the responder row", %{sup: sup} do
    helper = user(name: "Asha Sharma")
    e = sos_event(user())

    # Its own id is never the user's.
    r =
      Repo.insert!(%SosBharat.Safety.Responder{
        id: helper.id + 1_000_000,
        sos_event_id: e.id,
        user_id: helper.id,
        status: "accepted",
        accepted_at: DateTime.utc_now()
      })

    d = sup |> get(~p"/api/v1/admin/sos-events/#{e.id}") |> json_response(200)
    assert [%{"id" => rid, "user_id" => uid, "user" => card}] = d["responders"]
    assert {rid, uid, card["id"]} == {r.id, helper.id, helper.id}
    assert card["display_name"] == "Asha S."
  end

  test "SOS: list, detail, observer token, resolve; audited", %{sup: sup} do
    owner = user()
    e = sos_event(owner)

    assert [%{"id" => id}] =
             sup
             |> get(~p"/api/v1/admin/sos-events", %{status: "active"})
             |> json_response(200)
             |> Map.fetch!("data")

    assert id == e.id
    d = sup |> get(~p"/api/v1/admin/sos-events/#{e.id}") |> json_response(200)
    assert Map.has_key?(d, "timeline")

    %{"token" => t} =
      sup |> get(~p"/api/v1/admin/sos-events/#{e.id}/media-token") |> json_response(200)

    [_, p, _] = String.split(t, ".")
    claims = p |> Base.url_decode64!(padding: false) |> Jason.decode!()
    assert claims["video"]["canPublish"] == false
    assert claims["video"]["hidden"] == true

    assert %{"status" => "resolved"} =
             sup
             |> post(~p"/api/v1/admin/sos-events/#{e.id}/resolve", %{reason: "ok"})
             |> json_response(200)

    sup |> post(~p"/api/v1/admin/sos-events/#{e.id}/explode") |> problem(404)

    actions =
      sup
      |> get(~p"/api/v1/admin/audit-log", %{target_type: "sos_event"})
      |> json_response(200)
      |> Map.fetch!("data")
      |> Enum.map(& &1["action"])

    assert "sos.admin_watch" in actions
    assert "sos.admin_resolve" in actions
  end

  test "posts moderation and reports", %{sup: sup} do
    a = user()
    b = user()

    {:ok, post} =
      SosBharat.Community.create_post(a, %{
        "kind" => "post",
        "title" => "t",
        "body" => "b",
        "lat" => 26.9,
        "lng" => 75.8
      })

    {:ok, :ok} = SosBharat.Community.report_post(post, b, "spam")
    [r] = sup |> get(~p"/api/v1/admin/reports") |> json_response(200) |> Map.fetch!("data")

    assert sup
           |> post(~p"/api/v1/admin/reports/#{r["id"]}/resolve", %{action: "hide_post"})
           |> json_response(200)

    assert Repo.reload(post).status == "hidden"
    sup |> post(~p"/api/v1/admin/reports/#{r["id"]}/resolve", %{action: "nuke"}) |> problem(422)

    assert %{"status" => "active"} =
             sup
             |> patch(~p"/api/v1/admin/posts/#{post.id}", %{status: "active"})
             |> json_response(200)
  end

  test "config: typed keys", %{sup: sup} do
    assert sup |> get(~p"/api/v1/admin/config") |> json_response(200)

    assert sup
           |> put(~p"/api/v1/admin/config/sos.cancel_seconds", %{value: 15})
           |> json_response(200)

    assert SosBharat.Settings.get("sos.cancel_seconds") == 15
    sup |> put(~p"/api/v1/admin/config/sos.cancel_seconds", %{value: 999}) |> problem(422)
    sup |> put(~p"/api/v1/admin/config/evil.key", %{value: 1}) |> problem(422)
  end

  test "news CRUD, translations, sources", %{sup: sup} do
    n =
      sup
      |> post(~p"/api/v1/admin/news", %{
        title: "Helpline",
        body: "Dial 112",
        categories: ["safety"]
      })
      |> json_response(201)

    assert sup
           |> put(~p"/api/v1/admin/news/#{n["id"]}/translations/hi", %{
             title: "हेल्पलाइन",
             body: "112"
           })
           |> json_response(200)

    assert %{"title" => "Help"} =
             sup
             |> patch(~p"/api/v1/admin/news/#{n["id"]}", %{title: "Help"})
             |> json_response(200)

    assert sup |> get(~p"/api/v1/admin/news/sources") |> json_response(200)
    assert sup |> delete(~p"/api/v1/admin/news/#{n["id"]}") |> response(204)
  end

  test "stats, roles, permissions, point rules, broadcast dry run", %{sup: sup} do
    user(city: "Jaipur")
    assert %{"totals" => _} = sup |> get(~p"/api/v1/admin/stats/overview") |> json_response(200)

    assert "sos.read" in (sup
                          |> get(~p"/api/v1/admin/permissions")
                          |> json_response(200)
                          |> Map.fetch!("data"))

    role =
      sup
      |> post(~p"/api/v1/admin/roles", %{name: "viewer", permissions: ["stats.read"]})
      |> json_response(201)

    sup |> post(~p"/api/v1/admin/roles", %{name: "bad", permissions: ["root"]}) |> problem(422)
    assert sup |> delete(~p"/api/v1/admin/roles/#{role["id"]}") |> response(204)

    rule =
      sup
      |> post(~p"/api/v1/admin/point-rules", %{action: "custom", points: 3, frequency: "daily"})
      |> json_response(201)

    assert %{"points" => 4} =
             sup
             |> patch(~p"/api/v1/admin/point-rules/#{rule["id"]}", %{points: 4})
             |> json_response(200)

    assert %{"audience" => n, "sent" => false} =
             sup
             |> post(~p"/api/v1/admin/notifications/broadcast", %{
               title: "Hi",
               body: "Test",
               audience: %{city: "Jaipur"},
               dry_run: true
             })
             |> json_response(200)

    assert n >= 1
  end
end
