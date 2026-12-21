defmodule SosBharatWeb.ShopWhatsappTest do
  @moduledoc "docs/api.md §5.1: a shop's WhatsApp number is shown to others only when phone_public OR accepting_orders."
  use SosBharatWeb.ConnCase, async: false

  alias SosBharat.{Repo, Settings}
  alias SosBharat.Commerce.Shop

  @number "+919876543210"

  setup %{conn: conn} do
    Settings.put("features.post_kinds", ["offer"])
    on_exit(fn -> SosBharat.Cache.delete({:setting, "features.post_kinds"}) end)
    owner = user(name: "Owner")
    buyer = user(name: "Buyer")
    %{conn: conn, co: auth(conn, owner), cb: auth(conn, buyer)}
  end

  defp create_shop(co, extra \\ %{}) do
    co
    |> put(
      ~p"/api/v1/me/shop",
      Map.merge(
        %{
          name: "Chai Point",
          category: "beverages",
          whatsapp: "9876543210",
          lat: base_lat(),
          lng: base_lng()
        },
        extra
      )
    )
  end

  defp at, do: %{lat: base_lat(), lng: base_lng()}

  defp posts(co, shop) do
    valid_until = DateTime.utc_now() |> DateTime.add(5 * 86_400) |> DateTime.to_iso8601()
    base = %{title: "Fresh chai", body: "Hot and fresh", show_location: true} |> Map.merge(at())

    [
      co |> post(~p"/api/v1/posts", Map.put(base, :kind, "business")) |> json_response(201),
      co
      |> post(
        ~p"/api/v1/posts",
        Map.merge(base, %{
          kind: "offer",
          details: %{valid_until: valid_until, shop_id: shop["id"]}
        })
      )
      |> json_response(201)
    ]
  end

  # Everything a non-owner sees that carries the shop's WhatsApp.
  defp seen_by_others(conn, shop, post_ids) do
    page = conn |> get(~p"/api/v1/shops/#{shop["id"]}") |> json_response(200)
    [card] = conn |> get(~p"/api/v1/shops/nearby", at()) |> json_response(200) |> Map.get("data")

    search =
      conn
      |> get(~p"/api/v1/search/nearby", Map.merge(at(), %{q: "chai", types: "shop,post"}))
      |> json_response(200)
      |> Map.get("data")

    posts = Enum.map(post_ids, &(conn |> get(~p"/api/v1/posts/#{&1}") |> json_response(200)))

    [page["shop"]["whatsapp"], card["whatsapp"]] ++
      Enum.map(search, &(get_in(&1, ["shop", "whatsapp"]) || get_in(&1, ["post", "whatsapp"]))) ++
      Enum.map(posts, & &1["whatsapp"])
  end

  test "showcase-only shop: number hidden from everyone but the owner", %{
    co: co,
    cb: cb,
    conn: conn
  } do
    shop = create_shop(co) |> json_response(200)
    assert shop["accepting_orders"] == false
    assert shop["whatsapp"] == @number
    ids = posts(co, shop) |> Enum.map(& &1["id"])

    for viewer <- [cb, conn] do
      values = seen_by_others(viewer, shop, ids)
      assert length(values) >= 6
      assert Enum.all?(values, &is_nil/1), inspect(values)
    end

    assert co |> get(~p"/api/v1/me/shop") |> json_response(200) |> Map.get("whatsapp") == @number
  end

  test "phone_public shows it without online orders", %{co: co, cb: cb} do
    shop = create_shop(co, %{phone_public: true}) |> json_response(200)
    ids = posts(co, shop) |> Enum.map(& &1["id"])
    assert Enum.all?(seen_by_others(cb, shop, ids), &(&1 == @number))
  end

  test "online orders need a number and a one-time acknowledgement", %{co: co, cb: cb} do
    create_shop(co, %{whatsapp: nil, accepting_orders: true}) |> problem(422)
    body = create_shop(co, %{accepting_orders: true}) |> problem(422)
    assert body["errors"]["ack_whatsapp_orders"]

    shop = create_shop(co) |> json_response(200)
    ids = posts(co, shop) |> Enum.map(& &1["id"])
    assert Enum.all?(seen_by_others(cb, shop, ids), &is_nil/1)

    co |> patch(~p"/api/v1/me/shop/status", %{accepting_orders: true}) |> problem(422)

    on =
      co
      |> patch(~p"/api/v1/me/shop/status", %{accepting_orders: true, ack_whatsapp_orders: true})
      |> json_response(200)

    assert on["accepting_orders"] and on["whatsapp_orders_ack_at"]
    assert Enum.all?(seen_by_others(cb, shop, ids), &(&1 == @number))

    # The number can't be removed while orders are on.
    co |> put(~p"/api/v1/me/shop", %{whatsapp: nil}) |> problem(422)

    # Off again: hidden; back on: no second acknowledgement needed.
    co |> patch(~p"/api/v1/me/shop/status", %{accepting_orders: false}) |> json_response(200)
    assert Enum.all?(seen_by_others(cb, shop, ids), &is_nil/1)
    co |> patch(~p"/api/v1/me/shop/status", %{accepting_orders: true}) |> json_response(200)
    assert Enum.all?(seen_by_others(cb, shop, ids), &(&1 == @number))
  end

  test "the serializer rule, case by case" do
    now = DateTime.utc_now()
    s = %Shop{whatsapp: @number}

    assert Shop.public_whatsapp(%{s | phone_public: false, accepting_orders: false}) == nil
    assert Shop.public_whatsapp(%{s | phone_public: true, accepting_orders: false}) == @number

    assert Shop.public_whatsapp(%{s | accepting_orders: true, whatsapp_orders_ack_at: now}) ==
             @number

    # Imported/legacy shops accepting orders without the acknowledgement stay private.
    assert Shop.public_whatsapp(%{s | accepting_orders: true, whatsapp_orders_ack_at: nil}) == nil
    assert Shop.public_whatsapp(%Shop{whatsapp: nil, phone_public: true}) == nil
    assert Repo.aggregate(Shop, :count) == 0
  end
end
