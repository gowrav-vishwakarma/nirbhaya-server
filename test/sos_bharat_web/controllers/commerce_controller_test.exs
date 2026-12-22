defmodule SosBharatWeb.CommerceControllerTest do
  @moduledoc "Local commerce (docs/api.md §5): shops, catalog, quotes, orders, reviews, admin."
  use SosBharatWeb.ConnCase, async: false

  alias SosBharat.Commerce.{Order, Shop}
  alias SosBharat.Notifications.Workers.PushWorker

  # 0.001° latitude ≈ 111 m.
  defp at(dlat), do: %{lat: base_lat() + dlat, lng: base_lng()}

  defp shop_params(extra) do
    Map.merge(
      %{
        name: "Chai Point",
        category: "beverages",
        whatsapp: "9876543210",
        does_delivery: true,
        delivery_range_m: 2_000,
        delivery_charge: %{type: "flat", flat_paise: 2_000, free_above_paise: 30_000},
        min_order_paise: 5_000,
        upi_id: "chai@upi",
        accepts_cash: true,
        pickup_available: true,
        accepting_orders: true,
        ack_whatsapp_orders: true
      },
      Map.merge(at(0.0), extra)
    )
  end

  defp create_shop(c, extra \\ %{}),
    do: c |> put(~p"/api/v1/me/shop", shop_params(extra)) |> json_response(200)

  defp create_item(c, extra) do
    c
    |> post(
      ~p"/api/v1/me/shop/items",
      Map.merge(%{title: "Masala chai", price_paise: 2_000}, extra)
    )
    |> json_response(201)
  end

  defp order_params(shop, items, extra \\ %{}) do
    Map.merge(
      %{
        shop_id: shop["id"],
        items: items,
        fulfilment: "delivery",
        address_text: "12 MI Road, Jaipur",
        payment_method: "cash"
      },
      Map.merge(at(0.009), extra)
    )
  end

  defp place_order(c, params, key \\ nil) do
    c
    |> put_req_header("idempotency-key", key || "order-key-#{System.unique_integer([:positive])}")
    |> post(~p"/api/v1/orders", params)
  end

  setup %{conn: conn} do
    owner = user(name: "Owner")
    buyer = user(name: "Buyer")

    %{
      conn: conn,
      owner: owner,
      buyer: buyer,
      co: auth(conn, owner),
      cb: auth(conn, buyer)
    }
  end

  describe "my shop" do
    test "create, update, validation, status toggles and delete", %{conn: conn, co: co} do
      co |> get(~p"/api/v1/me/shop") |> problem(404, "no_shop")
      co |> put(~p"/api/v1/me/shop", Map.drop(shop_params(%{}), [:lat, :lng])) |> problem(422)
      co |> put(~p"/api/v1/me/shop", shop_params(%{category: "nope"})) |> problem(422)

      co
      |> put(~p"/api/v1/me/shop", shop_params(%{delivery_charge: %{type: "flat"}}))
      |> problem(422)

      co |> put(~p"/api/v1/me/shop", shop_params(%{delivery_range_m: 50_000})) |> problem(422)

      co
      |> put(~p"/api/v1/me/shop", shop_params(%{opening_hours: %{mon: [["21:00", "09:00"]]}}))
      |> problem(422)

      co
      |> put(~p"/api/v1/me/shop", shop_params(%{accepts_cash: false, upi_id: nil}))
      |> problem(422)

      s = create_shop(co)
      assert s["slug"] == "chai-point"
      assert s["status"] == "active"
      assert s["whatsapp"] == "+919876543210"

      assert s["delivery_charge"] == %{
               "type" => "flat",
               "flat_paise" => 2_000,
               "free_above_paise" => 30_000
             }

      s2 = co |> put(~p"/api/v1/me/shop", %{description: "Best chai"}) |> json_response(200)

      assert s2["id"] == s["id"] and s2["description"] == "Best chai" and
               s2["slug"] == "chai-point"

      assert %{"is_paused" => true, "is_open_now" => false} =
               co |> patch(~p"/api/v1/me/shop/status", %{is_paused: true}) |> json_response(200)

      # Public page by slug and by id.
      assert %{"shop" => %{"id" => id}} =
               conn |> get(~p"/api/v1/shops/chai-point") |> json_response(200)

      assert id == s["id"]
      conn |> get(~p"/api/v1/shops/#{s["id"]}") |> json_response(200)
      conn |> get(~p"/api/v1/shops/nope") |> problem(404)

      assert co |> delete(~p"/api/v1/me/shop") |> response(204)
      conn |> get(~p"/api/v1/shops/#{s["id"]}") |> problem(404)
    end

    test "a second user gets a unique slug; 401 without auth", %{conn: conn, co: co} do
      create_shop(co)
      other = auth(conn, user())
      assert create_shop(other)["slug"] =~ ~r/^chai-point-\d+$/
      conn |> put(~p"/api/v1/me/shop", shop_params(%{})) |> problem(401)
    end

    test "sections and items, ownership, limits and reorder", %{conn: conn, co: co} do
      create_shop(co)
      sec = co |> post(~p"/api/v1/me/shop/sections", %{name: "Hot drinks"}) |> json_response(201)
      sec2 = co |> post(~p"/api/v1/me/shop/sections", %{name: "Snacks"}) |> json_response(201)

      i1 = create_item(co, %{section_id: sec["id"], mrp_paise: 2_500, unit_label: "cup"})
      i2 = create_item(co, %{title: "Samosa", price_paise: 1_500})

      co
      |> post(~p"/api/v1/me/shop/items", %{title: "Bad", price_paise: 100, mrp_paise: 50})
      |> problem(422)

      co |> post(~p"/api/v1/me/shop/items", %{title: ""}) |> problem(422)

      # Logo upload for the shop and images for an item.
      up =
        co
        |> post(~p"/api/v1/uploads", %{purpose: "shop", content_type: "image/webp", size: 2000})
        |> json_response(201)

      assert %{"image_urls" => [_]} =
               co
               |> patch(~p"/api/v1/me/shop/items/#{i2["id"]}", %{upload_ids: [up["upload_id"]]})
               |> json_response(200)

      assert %{"in_stock" => false} =
               co
               |> patch(~p"/api/v1/me/shop/items/#{i1["id"]}/stock", %{in_stock: false})
               |> json_response(200)

      assert %{"data" => [%{"id" => a}, %{"id" => b}]} =
               co
               |> put(~p"/api/v1/me/shop/items/order", %{ids: [i2["id"], i1["id"]]})
               |> json_response(200)

      assert [a, b] == [i2["id"], i1["id"]]

      assert %{"data" => [%{"name" => "Snacks"}, _]} =
               co
               |> put(~p"/api/v1/me/shop/sections/order", %{ids: [sec2["id"], sec["id"]]})
               |> json_response(200)

      # Another shop owner can't touch my catalog or use my section.
      other = auth(conn, user())
      create_shop(other)
      other |> patch(~p"/api/v1/me/shop/items/#{i1["id"]}", %{title: "x"}) |> problem(404)
      other |> delete(~p"/api/v1/me/shop/items/#{i1["id"]}") |> problem(404)

      other
      |> patch(~p"/api/v1/me/shop/items/#{i1["id"]}/stock", %{in_stock: true})
      |> problem(404)

      other |> patch(~p"/api/v1/me/shop/sections/#{sec["id"]}", %{name: "x"}) |> problem(404)
      other |> delete(~p"/api/v1/me/shop/sections/#{sec["id"]}") |> problem(404)

      other
      |> post(~p"/api/v1/me/shop/items", %{title: "x", section_id: sec["id"]})
      |> problem(422)

      assert %{"data" => []} = other |> get(~p"/api/v1/me/shop/items") |> json_response(200)

      # Public page: in-stock items first.
      page = conn |> get(~p"/api/v1/shops/chai-point") |> json_response(200)

      assert [%{"title" => "Samosa"}, %{"title" => "Masala chai", "in_stock" => false}] =
               page["items"]

      assert length(page["sections"]) == 2

      # Section delete keeps items (section_id becomes nil).
      assert co |> delete(~p"/api/v1/me/shop/sections/#{sec["id"]}") |> response(204)
      assert %{"data" => items} = co |> get(~p"/api/v1/me/shop/items") |> json_response(200)
      assert Enum.all?(items, &is_nil(&1["section_id"]))
      assert co |> delete(~p"/api/v1/me/shop/items/#{i1["id"]}") |> response(204)
    end
  end

  describe "nearby and quote" do
    test "distance order, delivers_to_me, open_now and filters", %{conn: conn, co: co} do
      near = create_shop(co)
      far_owner = auth(conn, user())

      far =
        create_shop(
          far_owner,
          Map.merge(%{name: "Far Bakery", category: "bakery", does_delivery: false}, at(0.02))
        )

      paused_owner = auth(conn, user())
      paused = create_shop(paused_owner, Map.merge(%{name: "Sleepy"}, at(0.01)))
      paused_owner |> patch(~p"/api/v1/me/shop/status", %{is_paused: true}) |> json_response(200)

      conn |> get(~p"/api/v1/shops/nearby") |> problem(422)

      %{"data" => rows} = conn |> get(~p"/api/v1/shops/nearby", at(0.009)) |> json_response(200)
      # From the buyer: paused ≈ 111 m, near ≈ 1 km, far ≈ 1.2 km.
      assert Enum.map(rows, & &1["id"]) == [paused["id"], near["id"], far["id"]]
      [p, n, f] = rows
      assert n["distance_m"] in 990..1010
      assert n["delivers_here"]

      assert n["delivery_quote_preview"] == %{
               "charge_paise" => 2_000,
               "free_above_paise" => 30_000
             }

      assert n["is_open_now"]
      refute p["is_open_now"]
      refute f["delivers_here"]
      assert f["delivery_quote_preview"] == nil

      ids = fn params ->
        conn
        |> get(~p"/api/v1/shops/nearby", Map.merge(at(0.009), params))
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])
      end

      assert ids.(%{delivers_to_me: "true"}) == [paused["id"], near["id"]]
      assert ids.(%{open_now: "true"}) == [near["id"], far["id"]]
      assert ids.(%{category: "bakery"}) == [far["id"]]
      assert ids.(%{q: "slee"}) == [paused["id"]]

      # 2.5 km away: outside the 2 km delivery range.
      assert ids.(%{delivers_to_me: "true", lat: base_lat() - 0.0225}) == []

      # Paging.
      page1 =
        conn
        |> get(~p"/api/v1/shops/nearby", Map.merge(at(0.009), %{limit: 2}))
        |> json_response(200)

      assert Enum.map(page1["data"], & &1["id"]) == [paused["id"], near["id"]]
      assert length(page1["data"]) == 2

      page2 =
        conn
        |> get(
          ~p"/api/v1/shops/nearby",
          Map.merge(at(0.009), %{limit: 2, cursor: page1["next_cursor"]})
        )
        |> json_response(200)

      assert Enum.map(page2["data"], & &1["id"]) == [far["id"]]
    end

    test "quote: totals, free_above, range boundary, price on request, pickup", %{
      conn: conn,
      co: co
    } do
      shop = create_shop(co)
      chai = create_item(co, %{})
      ask = create_item(co, %{title: "Party order", price_paise: nil})

      q = fn items, extra ->
        conn
        |> post(
          ~p"/api/v1/shops/#{shop["id"]}/quote",
          Map.merge(%{items: items, fulfilment: "delivery"}, extra)
        )
        |> json_response(200)
      end

      r = q.([%{catalog_item_id: chai["id"], qty: 3}], at(0.009))

      assert %{
               "subtotal_paise" => 6_000,
               "delivery_charge_paise" => 2_000,
               "total_paise" => 8_000,
               "problems" => []
             } = r

      # free_above: 15 × ₹20 = ₹300.
      assert %{"delivery_charge_paise" => 0, "total_paise" => 30_000} =
               q.([%{catalog_item_id: chai["id"], qty: 15}], at(0.009))

      # Below min order (₹50).
      assert %{"problems" => [%{"code" => "below_min_order"}]} =
               q.([%{catalog_item_id: chai["id"], qty: 1}], at(0.009))

      # Range boundary: just inside 2000 m vs just outside.
      inside = q.([%{catalog_item_id: chai["id"], qty: 3}], at(0.0179))
      assert inside["distance_m"] <= 2_000 and inside["problems"] == []
      outside = q.([%{catalog_item_id: chai["id"], qty: 3}], at(0.0181))
      assert outside["distance_m"] > 2_000
      assert outside["problems"] == [%{"code" => "out_of_delivery_range"}]
      assert outside["delivery_charge_paise"] == nil and outside["total_paise"] == nil

      # Price on request: totals unknown.
      r =
        q.(
          [%{catalog_item_id: chai["id"], qty: 3}, %{catalog_item_id: ask["id"], qty: 1}],
          at(0.009)
        )

      assert r["subtotal_paise"] == nil and r["total_paise"] == nil
      assert %{"code" => "price_on_request", "item_id" => ask["id"]} in r["problems"]

      # Delivery without location; pickup needs none.
      assert %{"problems" => [%{"code" => "location_required"}]} =
               q.([%{catalog_item_id: chai["id"], qty: 3}], %{})

      assert %{"delivery_charge_paise" => 0, "total_paise" => 6_000, "problems" => []} =
               q.([%{catalog_item_id: chai["id"], qty: 3}], %{fulfilment: "pickup"})

      conn
      |> post(~p"/api/v1/shops/#{shop["id"]}/quote", %{items: [], fulfilment: "delivery"})
      |> problem(422)

      conn
      |> post(~p"/api/v1/shops/#{shop["id"]}/quote", %{
        items: [%{catalog_item_id: chai["id"], qty: 0}],
        fulfilment: "pickup"
      })
      |> problem(422)
    end

    test "quote with per_km and distance slabs", %{conn: conn, co: co} do
      shop =
        create_shop(co, %{
          delivery_charge: %{type: "per_km", base_paise: 1_000, per_km_paise: 500},
          min_order_paise: 0
        })

      chai = create_item(co, %{})
      body = %{items: [%{catalog_item_id: chai["id"], qty: 1}], fulfilment: "delivery"}

      # ~1.33 km → 2 km charged.
      assert %{"delivery_charge_paise" => 2_000} =
               conn
               |> post(~p"/api/v1/shops/#{shop["id"]}/quote", Map.merge(body, at(0.012)))
               |> json_response(200)

      co
      |> put(~p"/api/v1/me/shop", %{
        delivery_range_m: 5_000,
        delivery_charge: %{
          type: "distance_slabs",
          slabs: [%{upto_m: 1_000, paise: 0}, %{upto_m: 3_000, paise: 3_000}]
        }
      })
      |> json_response(200)

      assert %{"delivery_charge_paise" => 0} =
               conn
               |> post(~p"/api/v1/shops/#{shop["id"]}/quote", Map.merge(body, at(0.008)))
               |> json_response(200)

      assert %{"delivery_charge_paise" => 3_000} =
               conn
               |> post(~p"/api/v1/shops/#{shop["id"]}/quote", Map.merge(body, at(0.012)))
               |> json_response(200)

      # Inside delivery_range_m but beyond the last slab: out of range.
      assert %{"problems" => [%{"code" => "out_of_delivery_range"}]} =
               conn
               |> post(~p"/api/v1/shops/#{shop["id"]}/quote", Map.merge(body, at(0.036)))
               |> json_response(200)
    end
  end

  describe "orders" do
    setup %{co: co} do
      shop = create_shop(co)
      chai = create_item(co, %{max_per_order: 20})
      samosa = create_item(co, %{title: "Samosa", price_paise: 1_500})
      %{shop: shop, chai: chai, samosa: samosa}
    end

    test "place: server prices, idempotency, notifications, upi link", %{
      cb: cb,
      owner: owner,
      shop: shop,
      chai: chai,
      samosa: samosa
    } do
      params =
        order_params(shop, [
          %{catalog_item_id: chai["id"], qty: 2, note: "less sugar", unit_price_paise: 1},
          %{catalog_item_id: samosa["id"], qty: 2}
        ])

      cb |> post(~p"/api/v1/orders", params) |> problem(422)

      conn1 = place_order(cb, Map.put(params, :payment_method, "upi"), "order-key-0001")
      assert conn1.status == 201
      assert get_resp_header(conn1, "idempotent-replayed") == ["false"]
      %{"order" => o, "upi_link" => link} = json_response(conn1, 201)

      assert o["number"] =~ ~r/^SB-\d\d-\d{6,}$/
      assert o["status"] == "placed"

      assert o["subtotal_paise"] == 7_000 and o["delivery_charge_paise"] == 2_000 and
               o["total_paise"] == 9_000

      assert [%{"unit_price_paise" => 2_000, "qty" => 2, "note" => "less sugar"}, _] = o["items"]
      assert link =~ "upi://pay?"
      assert link =~ "pa=chai%40upi" and link =~ "am=90.00" and link =~ "tn=#{o["number"]}"

      assert_enqueued(worker: PushWorker, args: %{"user_id" => owner.id, "channel" => "orders"})

      replay = place_order(cb, params, "order-key-0001")
      assert replay.status == 200
      assert get_resp_header(replay, "idempotent-replayed") == ["true"]
      assert json_response(replay, 200)["order"]["id"] == o["id"]
      assert Repo.aggregate(Order, :count) == 1
      assert Repo.get!(Shop, shop["id"]).orders_count == 1
    end

    test "order errors", %{
      conn: conn,
      co: co,
      cb: cb,
      owner: owner,
      shop: shop,
      chai: chai,
      samosa: samosa
    } do
      line = [%{catalog_item_id: chai["id"], qty: 3}]

      place_order(cb, order_params(shop, line, at(0.03))) |> problem(422, "out_of_delivery_range")

      place_order(cb, order_params(shop, [%{catalog_item_id: chai["id"], qty: 1}]))
      |> problem(422, "below_min_order")

      place_order(cb, order_params(shop, [%{catalog_item_id: chai["id"], qty: 21}]))
      |> problem(422, "qty_over_max")

      place_order(cb, order_params(shop, line, %{address_text: nil})) |> problem(422)
      place_order(cb, order_params(shop, line, %{payment_method: "card"})) |> problem(422)

      co
      |> patch(~p"/api/v1/me/shop/items/#{samosa["id"]}/stock", %{in_stock: false})
      |> json_response(200)

      body =
        place_order(cb, order_params(shop, [%{catalog_item_id: samosa["id"], qty: 5}]))
        |> problem(422, "item_unavailable")

      assert body["errors"]["item_ids"] == [samosa["id"]]

      co |> put(~p"/api/v1/me/shop", %{upi_id: nil}) |> json_response(200)

      place_order(cb, order_params(shop, line, %{payment_method: "upi"}))
      |> problem(422, "payment_not_accepted")

      # Only showing products: open by its hours, but no online orders.
      assert %{"is_open_now" => true} =
               co
               |> patch(~p"/api/v1/me/shop/status", %{accepting_orders: false})
               |> json_response(200)

      place_order(cb, order_params(shop, line)) |> problem(422, "shop_closed")
      co |> patch(~p"/api/v1/me/shop/status", %{accepting_orders: true}) |> json_response(200)

      # Closed by opening hours: open only on a day that isn't today (IST).
      today =
        Enum.at(
          SosBharat.Commerce.Hours.days(),
          Date.day_of_week(SosBharat.Clock.today_ist()) - 1
        )

      other_day = Enum.find(SosBharat.Commerce.Hours.days(), &(&1 != today))

      co
      |> put(~p"/api/v1/me/shop", %{opening_hours: %{other_day => [["00:00", "24:00"]]}})
      |> json_response(200)

      place_order(cb, order_params(shop, line)) |> problem(422, "shop_closed")
      co |> put(~p"/api/v1/me/shop", %{opening_hours: %{}}) |> json_response(200)

      # Own shop; unknown shop; no auth.
      place_order(co, order_params(shop, line)) |> problem(422, "own_shop")
      place_order(cb, order_params(%{"id" => 0}, line)) |> problem(404)
      conn |> post(~p"/api/v1/orders", order_params(shop, line)) |> problem(401)
      _ = owner

      # Pickup works out of range.
      assert place_order(
               cb,
               order_params(shop, line, Map.merge(at(0.05), %{fulfilment: "pickup"}))
             ).status == 201

      # Three open orders per buyer per shop.
      assert place_order(cb, order_params(shop, line)).status == 201
      assert place_order(cb, order_params(shop, line)).status == 201
      place_order(cb, order_params(shop, line)) |> problem(429, "too_many_open_orders")
    end

    test "orders per hour are rate limited", %{conn: conn, shop: shop, chai: chai} do
      limits = Application.fetch_env!(:sos_bharat, :rate_limits)

      Application.put_env(
        :sos_bharat,
        :rate_limits,
        Keyword.put(limits, :orders, {1, :timer.hours(1)})
      )

      on_exit(fn -> Application.put_env(:sos_bharat, :rate_limits, limits) end)

      c = auth(conn, user())
      line = [%{catalog_item_id: chai["id"], qty: 3}]
      assert place_order(c, order_params(shop, line)).status == 201
      place_order(c, order_params(shop, line)) |> problem(429)
    end

    test "status machine, privacy and notifications",
         %{conn: conn, co: co, cb: cb, buyer: buyer, shop: shop, chai: chai} do
      %{"order" => o} =
        place_order(cb, order_params(shop, [%{catalog_item_id: chai["id"], qty: 3}]))
        |> json_response(201)

      id = o["id"]

      status = fn c, s, extra ->
        c |> post(~p"/api/v1/orders/#{id}/status", Map.merge(%{status: s}, extra))
      end

      # The shop sees no phone/address before accepting.
      seen = co |> get(~p"/api/v1/orders/#{id}") |> json_response(200)

      assert seen["buyer"]["phone"] == nil and seen["delivery_address_text"] == nil and
               seen["delivery_location"] == nil

      assert seen["upi_link"] == nil

      assert [%{"delivery_address_text" => nil}] =
               co
               |> get(~p"/api/v1/me/orders", %{role: "shop"})
               |> json_response(200)
               |> Map.fetch!("data")

      # Buyer sees their own data; strangers see nothing.
      assert cb
             |> get(~p"/api/v1/orders/#{id}")
             |> json_response(200)
             |> Map.fetch!("delivery_address_text")

      stranger = auth(conn, user())
      stranger |> get(~p"/api/v1/orders/#{id}") |> problem(404)
      status.(stranger, "accepted", %{}) |> problem(404)

      assert %{"data" => []} =
               stranger |> get(~p"/api/v1/me/orders", %{role: "shop"}) |> json_response(200)

      assert %{"data" => []} = co |> get(~p"/api/v1/me/orders") |> json_response(200)

      # Forbidden transitions by role.
      status.(cb, "accepted", %{}) |> problem(409, "invalid_transition")
      status.(co, "delivered", %{}) |> problem(409, "invalid_transition")
      status.(co, "cancelled_by_buyer", %{}) |> problem(409, "invalid_transition")
      status.(co, "bogus", %{}) |> problem(422)

      assert %{
               "status" => "accepted",
               "buyer" => %{"phone" => phone},
               "delivery_address_text" => addr
             } =
               status.(co, "accepted", %{}) |> json_response(200)

      assert phone == buyer.phone and addr == "12 MI Road, Jaipur"

      assert_enqueued(
        worker: PushWorker,
        args: %{"user_id" => buyer.id, "data" => %{"type" => "order"}}
      )

      # Buyer can only cancel while placed.
      status.(cb, "cancelled_by_buyer", %{}) |> problem(409, "invalid_transition")
      assert status.(co, "preparing", %{}) |> json_response(200)
      # Pickup statuses on a delivery order.
      status.(co, "ready_for_pickup", %{}) |> problem(409, "invalid_transition")
      # Review before completion.
      cb
      |> post(~p"/api/v1/orders/#{id}/review", %{rating: 5})
      |> problem(409, "order_not_completed")

      assert status.(co, "out_for_delivery", %{}) |> json_response(200)
      # No cancelling after dispatch.
      status.(co, "cancelled_by_shop", %{reason: "x"}) |> problem(409, "invalid_transition")
      d = status.(co, "delivered", %{}) |> json_response(200)

      assert Enum.map(d["status_history"], & &1["status"]) ==
               ~w(placed accepted preparing out_for_delivery delivered)

      # Reviews: buyer only, once.
      co |> post(~p"/api/v1/orders/#{id}/review", %{rating: 5}) |> problem(403)
      cb |> post(~p"/api/v1/orders/#{id}/review", %{rating: 9}) |> problem(422)

      assert cb
             |> post(~p"/api/v1/orders/#{id}/review", %{rating: 4, text: "Good"})
             |> json_response(201)

      cb |> post(~p"/api/v1/orders/#{id}/review", %{rating: 4}) |> problem(422)
      # The app then stops asking for a rating.
      refute d["reviewed"]
      assert %{"reviewed" => true} = cb |> get(~p"/api/v1/orders/#{id}") |> json_response(200)

      assert %{"data" => [%{"reviewed" => true}]} =
               cb |> get(~p"/api/v1/me/orders") |> json_response(200)

      page = conn |> get(~p"/api/v1/shops/#{shop["id"]}") |> json_response(200)
      assert page["shop"]["rating_avg"] == 4.0 and page["shop"]["rating_count"] == 1
      assert [%{"rating" => 4, "text" => "Good", "name" => "Buyer"}] = page["reviews"]

      assert %{
               "orders" => 1,
               "completed" => 1,
               "revenue_paise" => 8_000,
               "top_items" => [%{"qty" => 3}]
             } =
               co |> get(~p"/api/v1/me/shop/stats") |> json_response(200)
    end

    test "buyer cancel, shop reject and shop cancel need a reason",
         %{cb: cb, co: co, owner: owner, shop: shop, chai: chai} do
      new = fn extra ->
        place_order(cb, order_params(shop, [%{catalog_item_id: chai["id"], qty: 3}], extra))
        |> json_response(201)
        |> get_in(["order", "id"])
      end

      a = new.(%{})

      assert %{"status" => "cancelled_by_buyer"} =
               cb
               |> post(~p"/api/v1/orders/#{a}/status", %{status: "cancelled_by_buyer"})
               |> json_response(200)

      assert_enqueued(worker: PushWorker, args: %{"user_id" => owner.id, "channel" => "orders"})

      b = new.(%{})

      assert %{"status" => "rejected"} =
               co
               |> post(~p"/api/v1/orders/#{b}/status", %{status: "rejected"})
               |> json_response(200)

      c = new.(%{fulfilment: "pickup"})
      co |> post(~p"/api/v1/orders/#{c}/status", %{status: "accepted"}) |> json_response(200)
      co |> post(~p"/api/v1/orders/#{c}/status", %{status: "out_for_delivery"}) |> problem(409)
      co |> post(~p"/api/v1/orders/#{c}/status", %{status: "cancelled_by_shop"}) |> problem(422)

      assert %{"status" => "cancelled_by_shop", "cancel_reason" => "Out of milk"} =
               co
               |> post(~p"/api/v1/orders/#{c}/status", %{
                 status: "cancelled_by_shop",
                 reason: "Out of milk"
               })
               |> json_response(200)

      # Open orders block deleting the shop.
      d = new.(%{fulfilment: "pickup"})
      co |> delete(~p"/api/v1/me/shop") |> problem(409, "open_orders")
      co |> post(~p"/api/v1/orders/#{d}/status", %{status: "accepted"}) |> json_response(200)

      co
      |> post(~p"/api/v1/orders/#{d}/status", %{status: "ready_for_pickup"})
      |> json_response(200)

      co |> post(~p"/api/v1/orders/#{d}/status", %{status: "picked_up"}) |> json_response(200)
      assert co |> delete(~p"/api/v1/me/shop") |> response(204)

      # Buyers keep their history.
      assert %{"data" => [%{"shop" => %{"id" => nil, "name" => "Chai Point"}} | _]} =
               cb |> get(~p"/api/v1/me/orders") |> json_response(200)
    end
  end

  describe "admin" do
    test "shops.read and shops.moderate", %{conn: conn, co: co, cb: cb} do
      shop = create_shop(co)
      chai = create_item(co, %{})

      place_order(cb, order_params(shop, [%{catalog_item_id: chai["id"], qty: 3}]))
      |> json_response(201)

      none = admin_auth(conn, admin(["users.read"]))
      none |> get(~p"/api/v1/admin/shops") |> problem(403)
      none |> get(~p"/api/v1/admin/orders") |> problem(403)

      reader = admin_auth(conn, admin(["shops.read"]))

      assert %{"data" => [%{"id" => sid, "owner" => %{"name" => "Owner"}}]} =
               reader |> get(~p"/api/v1/admin/shops") |> json_response(200)

      assert sid == shop["id"]

      assert %{"items" => [_]} =
               reader |> get(~p"/api/v1/admin/shops/#{sid}") |> json_response(200)

      # Admins see the address even before acceptance.
      assert %{"data" => [%{"delivery_address_text" => "12 MI Road, Jaipur"}]} =
               reader |> get(~p"/api/v1/admin/orders") |> json_response(200)

      reader |> patch(~p"/api/v1/admin/shops/#{sid}", %{status: "hidden"}) |> problem(403)

      mod = admin_auth(conn, admin(["shops.read", "shops.moderate"]))
      mod |> patch(~p"/api/v1/admin/shops/#{sid}", %{status: "gone"}) |> problem(422)

      assert %{"status" => "blocked"} =
               mod
               |> patch(~p"/api/v1/admin/shops/#{sid}", %{status: "blocked", reason: "spam"})
               |> json_response(200)

      conn |> get(~p"/api/v1/shops/#{sid}") |> problem(404)
      assert Repo.get_by(SosBharat.AuditLog, action: "shop.moderated")
      assert "shops.moderate" in SosBharat.Admin.permissions()
    end
  end
end
