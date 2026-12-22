defmodule SosBharatWeb.EveryEndpointTest do
  @moduledoc """
  Endpoints no other test calls successfully. `ApiContract` checks each answer against
  `priv/openapi.json`; the last test makes sure no endpoint is left out.
  """
  use SosBharatWeb.ConnCase, async: true

  alias SosBharat.Commerce.ShopReview
  alias SosBharat.Moderation.{Grant, Nomination}
  alias SosBharat.Safety.{Responder, SosAlert, SosLocation}

  setup %{conn: conn} do
    a = user(name: "Asha Verma")
    b = user(name: "Ravi Jain")
    %{a: a, b: b, ca: auth(conn, a), cb: auth(conn, b), staff: admin_auth(conn, admin())}
  end

  defp ok(conn, status \\ 200), do: json_response(conn, status)
  defp done(conn), do: assert(response(conn, 204) == "")

  test "profile: photo, places, accessories, other devices", %{a: a, ca: ca} do
    file = %{purpose: "avatar", content_type: "image/webp", size: 1000}
    up = ca |> post(~p"/api/v1/uploads", file) |> ok(201)
    ca |> post(~p"/api/v1/uploads/#{up["upload_id"]}/complete") |> ok()
    assert (ca |> put(~p"/api/v1/me/avatar", %{upload_id: up["upload_id"]}) |> ok())["avatar_url"]

    p = place(a)
    assert [%{"id" => _}] = (ca |> get(~p"/api/v1/me/places") |> ok())["data"]
    assert (ca |> patch(~p"/api/v1/me/places/#{p.id}", %{name: "Shop"}) |> ok())["name"] == "Shop"

    band = %{name: "Band", kind: "ble_button", identifier: "AA:BB"}
    acc = ca |> post(~p"/api/v1/me/accessories", band) |> ok(201)

    assert (ca |> patch(~p"/api/v1/me/accessories/#{acc["id"]}", %{name: "Red"}) |> ok())["name"] ==
             "Red"

    ca |> post(~p"/api/v1/auth/logout-others") |> done()
  end

  test "declining: contact request, alert, call, check-in suggestion", ctx do
    %{a: a, b: b, ca: ca, cb: cb} = ctx
    req = contact(a, b, %{status: "pending"})

    assert %{"status" => "declined"} =
             cb |> post(~p"/api/v1/me/contact-requests/#{req.id}/decline") |> ok()

    c = user()
    contact(a, c, %{can_raise_sos: true})
    cc = auth(ctx.conn, c)
    e = sos_event(a)
    al = Repo.insert!(%SosAlert{sos_event_id: e.id, recipient_id: c.id, kind: "contact"})

    assert %{"status" => "declined"} = cc |> post(~p"/api/v1/sos-alerts/#{al.id}/decline") |> ok()

    call = ca |> post(~p"/api/v1/calls", %{callee_id: c.id}) |> ok(201)

    assert %{"call" => %{"status" => "declined"}} =
             cc |> post(~p"/api/v1/calls/#{call["call"]["id"]}/decline") |> ok()

    s =
      cc
      |> post(~p"/api/v1/contacts/#{a.id}/checkin-suggestion", %{
        window_start: "08:00",
        deadline: "11:00",
        days: [1, 2]
      })
      |> ok(201)

    assert %{"suggestion" => %{"status" => "declined"}} =
             ca |> post(~p"/api/v1/checkin-suggestions/#{s["id"]}/decline") |> ok()
  end

  test "rating a helper; staff read ratings and suggestions", ctx do
    e = sos_event(ctx.a, %{status: "resolved", ended_at: DateTime.utc_now()})

    Repo.insert!(%Responder{
      sos_event_id: e.id,
      user_id: ctx.b.id,
      status: "arrived",
      accepted_at: DateTime.utc_now()
    })

    items = [%{receiver_id: ctx.b.id, rating: 5, text: "Came fast"}]

    assert %{"data" => [%{"rating" => 5}]} =
             ctx.ca |> post(~p"/api/v1/sos-events/#{e.id}/feedback", %{items: items}) |> ok()

    assert [_] = (ctx.staff |> get(~p"/api/v1/admin/feedback") |> ok())["data"]

    # Everything staff see about this SOS and about its owner, with something in every list.
    contact(ctx.a, ctx.b)
    place(ctx.a)
    post_row(ctx.a)
    Repo.insert!(%SosAlert{sos_event_id: e.id, recipient_id: ctx.b.id, kind: "contact"})
    now = DateTime.utc_now()
    here = SosBharat.Geo.point(base_lat(), base_lng())
    Repo.insert!(%SosLocation{sos_event_id: e.id, geo: here, accuracy_m: 9.5, recorded_at: now})
    SosBharat.AuditLog.record({:user, ctx.a.id}, "sos.resolved", {:sos_event, e.id}, %{}, "::1")
    point_rule("daily_open", 1, "daily")
    SosBharat.Rewards.award(ctx.a.id, "daily_open")
    new = user(name: "Invited")
    Repo.insert!(%SosBharat.Accounts.Referral{referrer_id: ctx.a.id, referred_id: new.id})

    sos = ctx.staff |> get(~p"/api/v1/admin/sos-events/#{e.id}") |> ok()
    for k <- ~w(alerts feedback timeline trail responders), do: assert(sos[k] != [], k)
    u = ctx.staff |> get(~p"/api/v1/admin/users/#{ctx.a.id}") |> ok()
    for k <- ~w(contacts places posts referrals sos_events), do: assert(u[k] != [], k)
    assert u["points"]["recent"] != []
    assert (ctx.ca |> get(~p"/api/v1/me/points") |> ok())["recent"] != []

    ctx.ca
    |> post(~p"/api/v1/suggestions", %{topic: "app_feature", body: "More languages"})
    |> ok(201)

    assert [_] = (ctx.staff |> get(~p"/api/v1/admin/suggestions") |> ok())["data"]
  end

  test "ending a trip, unliking a comment", ctx do
    c = contact(ctx.a, ctx.b)

    trip = %{
      destination: %{lat: base_lat() + 0.01, lng: base_lng(), label: "Home"},
      expected_arrival_at: DateTime.utc_now() |> DateTime.add(1800) |> DateTime.to_iso8601(),
      share_with: [c.id],
      lat: base_lat(),
      lng: base_lng()
    }

    t = ctx.ca |> post(~p"/api/v1/trips", trip) |> ok(201)

    assert %{"status" => "cancelled"} =
             ctx.ca |> post(~p"/api/v1/trips/#{t["id"]}/cancel") |> ok()

    p = post_row(ctx.b)
    com = ctx.ca |> post(~p"/api/v1/posts/#{p.id}/comments", %{body: "Nice"}) |> ok(201)
    ctx.cb |> put(~p"/api/v1/comments/#{com["id"]}/like")
    conn = ctx.cb |> delete(~p"/api/v1/comments/#{com["id"]}/like")
    assert conn.status in [200, 204]
  end

  test "shop sections; staff open an order", ctx do
    shop = shop(ctx.a)
    s = ctx.ca |> post(~p"/api/v1/me/shop/sections", %{name: "Atta"}) |> ok(201)
    path = ~p"/api/v1/me/shop/sections/#{s["id"]}"
    assert (ctx.ca |> patch(path, %{name: "Flour"}) |> ok())["name"] == "Flour"
    assert [%{"name" => "Flour"}] = (ctx.ca |> get(~p"/api/v1/me/shop/sections") |> ok())["data"]

    line = item(shop, "Atta 5 kg")

    order =
      ctx.cb
      |> put_req_header("idempotency-key", "every-endpoint-1")
      |> post(~p"/api/v1/orders", %{
        shop_id: shop.id,
        fulfilment: "pickup",
        payment_method: "cash",
        items: [%{catalog_item_id: line.id, qty: 1}]
      })
      |> ok(201)

    id = order["order"]["id"]
    assert (ctx.staff |> get(~p"/api/v1/admin/orders/#{id}") |> ok())["id"] == id

    Repo.insert!(%ShopReview{shop_id: shop.id, order_id: id, buyer_id: ctx.b.id, rating: 5})
    seen = ctx.staff |> get(~p"/api/v1/admin/shops/#{shop.id}") |> ok()
    for k <- ~w(items reviews sections), do: assert(seen[k] != [], k)
  end

  test "moderators hold a post and flag a lower moderator", ctx do
    low = grant(ctx.b, "district_1")
    grant(ctx.a, "state")
    p = post_row(user())
    ctx.ca |> post(~p"/api/v1/mod/posts/#{p.id}/hold", %{reason: "spam"}) |> ok()
    ctx.ca |> post(~p"/api/v1/mod/moderators/#{low.id}/flag", %{reason: "unfair"}) |> ok()
  end

  test "staff: community moderators", %{staff: staff, a: a, b: b} do
    g = grant(a, "district_1")
    assert %{"id" => _} = staff |> get(~p"/api/v1/admin/moderators/#{g.id}") |> ok()
    assert %{"ranks" => _} = staff |> get(~p"/api/v1/admin/moderators/settings") |> ok()
    staff |> post(~p"/api/v1/admin/moderators/reapply", %{rank: "district_1"}) |> ok()
    block = %{user_id: b.id, blocked: true}
    staff |> post(~p"/api/v1/admin/moderators/promotion-block", block) |> ok()
    n = Repo.insert!(%Nomination{user_id: a.id, rank: "state", state: a.state, points: 4000})

    staff
    |> post(~p"/api/v1/admin/moderator-nominations/#{n.id}/decline", %{reason: "Too new"})
    |> ok()
  end

  test "staff: own account, admins, roles, signing a user out", %{staff: staff, a: a} do
    assert (staff |> patch(~p"/api/v1/admin/me", %{name: "Boss"}) |> ok())["name"] == "Boss"
    other = admin(["users.read"])
    assert length((staff |> get(~p"/api/v1/admin/admins") |> ok())["data"]) >= 2
    assert (staff |> get(~p"/api/v1/admin/roles") |> ok())["data"] != []
    role = %{name: "helpers", permissions: ["users.read"]}
    staff |> patch(~p"/api/v1/admin/roles/#{other.role_id}", role) |> ok()
    staff |> delete(~p"/api/v1/admin/admins/#{other.id}") |> done()
    staff |> post(~p"/api/v1/admin/users/#{a.id}/logout-all") |> done()
    new = %{current_password: "correct horse battery", new_password: "another horse battery"}
    staff |> post(~p"/api/v1/admin/me/password", new) |> done()
  end

  test "staff: news and points", %{staff: staff} do
    news = %{title: "Rain", body: "Heavy rain", language: "en", categories: ["general"]}
    id = (staff |> post(~p"/api/v1/admin/news", news) |> ok(201))["id"]
    path = ~p"/api/v1/admin/news/#{id}/translations/hi"
    staff |> put(path, %{title: "बारिश", body: "तेज़ बारिश"}) |> ok()
    assert %{"id" => ^id} = staff |> get(~p"/api/v1/admin/news/#{id}") |> ok()
    staff |> delete(path) |> done()
    staff |> post(~p"/api/v1/admin/news/fetch") |> ok(202)

    feed = %{url: "https://example.com/rss", categories: ["general"], is_indian: true}
    staff |> put(~p"/api/v1/admin/news/sources", %{rss: [feed]}) |> ok()

    rule = point_rule("daily_open", 1, "daily")
    user(points: 50)
    assert [_ | _] = (staff |> get(~p"/api/v1/admin/point-rules") |> ok())["data"]
    assert [_ | _] = (staff |> get(~p"/api/v1/admin/leaderboard") |> ok())["data"]
    staff |> delete(~p"/api/v1/admin/point-rules/#{rule.id}") |> done()
  end

  test "pincodes", %{conn: conn} do
    row = %SosBharat.Pincode{pincode: "302001", office: "Jaipur GPO", district: "Jaipur"}
    Repo.insert!(%{row | state: "Rajasthan", geo: SosBharat.Geo.point(base_lat(), base_lng())})
    found = (conn |> get(~p"/api/v1/places/search", %{q: "302001"}) |> ok())["data"]
    assert [%{"district" => "Jaipur", "state" => "Rajasthan"}] = found
  end

  test "openapi.json has every endpoint, and nothing that is gone", %{conn: conn} do
    file = conn |> get("/api/v1/openapi.json") |> json_response(200)
    assert file == SosBharat.ApiContract.spec()

    routes =
      for %{path: "/api/v1/" <> _ = p, verb: v, plug: plug} <- SosBharatWeb.Router.__routes__(),
          String.starts_with?(inspect(plug), "SosBharatWeb."),
          not String.starts_with?(p, "/api/v1/dev/"),
          p != "/api/v1/openapi.json",
          do: {SosBharat.ApiContract.openapi_path(p), to_string(v)}

    documented = for {p, ops} <- file["paths"], {verb, _} <- ops, do: {p, verb}
    assert Enum.sort(routes) == Enum.sort(documented)

    for {p, ops} <- file["paths"], {verb, op} <- ops do
      assert Enum.any?(op["responses"], fn {s, _} -> s < "300" end),
             "#{verb} #{p} has no successful answer: add a test, then `mix sos.openapi`"
    end
  end

  defp grant(user, rank) do
    level = if rank == "state", do: "state", else: "district"

    Repo.insert!(%Grant{
      user_id: user.id,
      rank: rank,
      level: level,
      state: user.state,
      district_code: if(level == "district", do: user.district_code),
      label: "x",
      source: "appointed",
      rank_since: DateTime.utc_now(),
      rights: SosBharat.Moderation.template(rank)["rights"]
    })
  end
end
