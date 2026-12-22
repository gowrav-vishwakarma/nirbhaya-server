defmodule SosBharatWeb.SearchTest do
  @moduledoc "Nearby search (docs/api.md §7): matching, ranking, filters, cursor, suggest, synonyms."
  use SosBharatWeb.ConnCase, async: true
  import Ecto.Query

  alias SosBharat.Commerce.Hours
  alias SosBharat.Repo

  @here %{lat: 26.9124, lng: 75.7873}

  defp search(conn, q, extra \\ %{}) do
    conn
    |> get(~p"/api/v1/search/nearby", Map.merge(Map.put(@here, :q, q), extra))
    |> json_response(200)
  end

  defp titles(body),
    do:
      Enum.map(body["data"], fn
        %{"type" => "item", "item" => i} -> i["title"]
        %{"type" => "shop", "shop" => s} -> s["name"]
        %{"type" => "post", "post" => p} -> p["title"]
      end)

  setup do
    owner = user()
    near = shop(owner, 0.002, 0.0, %{name: "Sharma Kirana"})
    far = shop(user(), 0.03, 0.0, %{name: "Gupta General Store"})
    %{owner: owner, near: near, far: far}
  end

  test "typos, partial words, Hindi script and Hinglish find the same product", %{
    conn: conn,
    near: near
  } do
    item(near, "Aashirvaad Atta 5kg", %{unit_label: "5 kg"})
    item(near, "Everest Garam Masala")
    item(near, "Amul Taaza Milk 500ml")

    for q <- ["atta", "aata", "आटा", "આટો", "gehun ka atta", "AATA!!"] do
      assert "Aashirvaad Atta 5kg" in titles(search(conn, q)), "#{q} should find atta"
    end

    assert "Everest Garam Masala" in titles(search(conn, "masa"))
    assert "Everest Garam Masala" in titles(search(conn, "masla"))
    assert "Amul Taaza Milk 500ml" in titles(search(conn, "doodh"))
    assert "Amul Taaza Milk 500ml" in titles(search(conn, "दूध"))
    refute "Amul Taaza Milk 500ml" in titles(search(conn, "atta"))
  end

  test "result shape, nearest first, radius, hidden content never appears", %{
    conn: conn,
    near: near,
    far: far
  } do
    a = item(near, "Basmati Rice 1kg", %{mrp_paise: 6000, image_keys: ["catalog/r.jpg"]})
    b = item(far, "Basmati Rice 1kg")
    item(near, "Basmati Rice hidden", %{status: "hidden"})
    blocked = shop(user(), 0.001, 0.0, %{status: "blocked"})
    item(blocked, "Basmati Rice blocked shop")

    body = search(conn, "basmati", %{radius_m: 10_000})
    ids = for %{"type" => "item", "item" => i} <- body["data"], do: i["id"]
    assert ids == [a.id, b.id]

    [first | _] = body["data"]
    assert first["item"]["price_paise"] == 5000
    assert first["item"]["mrp_paise"] == 6000
    assert first["item"]["image_url"] =~ "catalog/r.jpg"
    assert first["item"]["in_stock"]

    assert %{"id" => _, "slug" => _, "name" => "Sharma Kirana", "is_open_now" => true} =
             first["shop"]

    assert first["distance_m"] in 200..240
    assert is_float(first["score"])

    # Default radius is 5 km: the far shop (~3.3 km) is in, at 2 km it is out.
    assert ids(search(conn, "basmati", %{radius_m: 2000})) == [a.id]
  end

  defp ids(body), do: for(%{"item" => i} <- body["data"], do: i["id"])

  test "in stock and open shops rank higher; filters", %{conn: conn, near: near} do
    out = item(near, "Parle G biscuit", %{in_stock: false})
    closed = shop(user(), 0.0021, 0.0, %{opening_hours: %{"mon" => [["00:00", "00:01"]]}})
    shut = item(closed, "Parle G biscuit")
    open = item(shop(user(), 0.0022, 0.0), "Parle G biscuit")

    assert ids(search(conn, "parle", %{types: "item"})) == [open.id, shut.id, out.id]
    assert ids(search(conn, "parle", %{in_stock: "true"})) == [open.id, shut.id]

    assert ids(search(conn, "parle", %{open_now: "true"})) |> Enum.sort() ==
             Enum.sort([open.id, out.id])
  end

  test "shops and business posts; types filter; delivers_to_me", %{
    conn: conn,
    owner: owner,
    near: near
  } do
    {:ok, _} =
      near
      |> Ecto.Changeset.change(does_delivery: true, delivery_range_m: 1000)
      |> Repo.update()

    item(near, "Kirana combo pack")

    post_row(owner, 0.001, %{kind: "business", title: "Kirana sale today"})
    post_row(owner, 0.001, %{kind: "post", title: "Kirana gossip"})
    post_row(owner, 0.001, %{kind: "testimonial", title: "Kirana thanks"})

    body = search(conn, "kirana")
    # "kirana" is a synonym of "grocery", the category of both shops.
    types = body["data"] |> Enum.map(& &1["type"]) |> Enum.sort()
    assert types == ~w(item post post shop shop)
    assert "Kirana sale today" in titles(body)
    refute "Kirana thanks" in titles(body)

    # Ordinary posts are found too, after the ones that offer something.
    posts = for %{"type" => "post", "post" => p} <- body["data"], do: p["title"]
    assert posts == ["Kirana sale today", "Kirana gossip"]

    shop = Enum.find(body["data"], &(&1["type"] == "shop"))["shop"]
    assert shop["name"] == "Sharma Kirana"
    assert shop["delivers_here"]

    assert search(conn, "kirana", %{types: "shop"})["data"]
           |> Enum.map(&{&1["type"], &1["shop"]["name"]}) ==
             [{"shop", "Sharma Kirana"}, {"shop", "Gupta General Store"}]

    assert search(conn, "kirana", %{delivers_to_me: "true", types: "post"})["data"] == []

    conn
    |> get(~p"/api/v1/search/nearby", Map.merge(@here, %{q: "kirana", types: "bogus"}))
    |> problem(422)
  end

  test "keyset cursor pages through every result once", %{conn: conn, near: near} do
    made =
      for n <- 1..7 do
        s = if rem(n, 2) == 0, do: near, else: shop(user(), 0.001 * n, 0.0)
        item(s, "Soap bar #{n}").id
      end

    {seen, pages} =
      Stream.unfold({nil, 0}, fn
        {:done, _} ->
          nil

        {cursor, n} ->
          params = if cursor, do: %{limit: 3, cursor: cursor}, else: %{limit: 3}
          body = search(conn, "soap", Map.put(params, :types, "item"))
          next = body["next_cursor"]
          {ids(body), {next || :done, n + 1}}
      end)
      |> Enum.to_list()
      |> then(&{List.flatten(&1), length(&1)})

    assert Enum.sort(seen) == Enum.sort(made)
    assert pages == 3
  end

  test "validation", %{conn: conn} do
    conn |> get(~p"/api/v1/search/nearby", %{q: "atta"}) |> problem(422)
    conn |> get(~p"/api/v1/search/nearby", Map.put(@here, :q, "a")) |> problem(422)
    conn |> get(~p"/api/v1/search/nearby", Map.put(@here, :q, "!!")) |> problem(422)

    conn
    |> get(~p"/api/v1/search/nearby", Map.put(@here, :q, String.duplicate("a", 81)))
    |> problem(422)

    conn
    |> get(~p"/api/v1/search/nearby", Map.merge(@here, %{q: "atta", cursor: "nope"}))
    |> problem(422, "bad_cursor")
  end

  test "suggest completes item and shop names within 10 km", %{conn: conn, near: near, far: far} do
    item(near, "Amul Butter 100g")
    item(near, "Amul Butter 100g")
    item(far, "Butter Chicken Masala")
    item(shop(user(), 0.2, 0.0), "Butter far away")

    body =
      conn
      |> get(~p"/api/v1/search/suggest", Map.put(@here, :q, "butt"))
      |> json_response(200)

    texts = Enum.map(body["data"], & &1["text"])
    assert hd(texts) == "Butter Chicken Masala"
    assert "Amul Butter 100g" in texts
    assert length(texts) == 2

    body =
      conn |> get(~p"/api/v1/search/suggest", Map.put(@here, :q, "shar")) |> json_response(200)

    assert [%{"text" => "Sharma Kirana", "type" => "shop"}] = body["data"]
  end

  test "SQL opening hours agree with Commerce.Hours" do
    hours = [
      %{},
      %{"mon" => [["09:00", "13:00"], ["16:00", "21:00"]]},
      %{"tue" => [["00:00", "24:00"]]},
      %{"sun" => [["23:00", "24:00"]], "sat" => [["00:00", "01:00"]]}
    ]

    times =
      for d <- 0..6, m <- [0, 30, 210, 540, 779, 780, 959, 1259, 1260, 1439] do
        DateTime.add(~U[2026-12-20 18:30:00.000000Z], d * 86_400 + m * 60)
      end

    for h <- hours, t <- times do
      %{rows: [[sql]]} = Repo.query!("SELECT sb_hours_open($1::jsonb, $2)", [h, t])
      assert sql == Hours.open?(h, t), "#{inspect(h)} at #{t}"
    end
  end

  describe "admin synonyms" do
    test "CRUD under config.write, audited, used by search", %{conn: conn, near: near} do
      item(near, "Organic Quinoa 1kg")
      assert search(conn, "kinuva")["data"] == []

      ca = admin_auth(conn, admin(["config.write"]))

      s =
        ca
        |> post(~p"/api/v1/admin/search-synonyms", %{term: " Kinuva ", canonical: "Quinoa"})
        |> json_response(201)

      assert %{"term" => "kinuva", "canonical" => "quinoa"} = s
      assert "Organic Quinoa 1kg" in titles(search(conn, "kinuva"))

      ca
      |> post(~p"/api/v1/admin/search-synonyms", %{term: "kinuva", canonical: "x"})
      |> problem(422)

      list =
        ca |> get(~p"/api/v1/admin/search-synonyms", %{q: "quin"}) |> json_response(200)

      assert [%{"term" => "kinuva"}] = list["data"]

      ca
      |> patch(~p"/api/v1/admin/search-synonyms/#{s["id"]}", %{canonical: "sugar"})
      |> json_response(200)

      assert ca |> delete(~p"/api/v1/admin/search-synonyms/#{s["id"]}") |> response(204)

      assert Repo.aggregate(
               where(SosBharat.AuditLog, [a], like(a.action, "search_synonym.%")),
               :count
             ) == 3

      conn
      |> admin_auth(admin(["news.read"]))
      |> get(~p"/api/v1/admin/search-synonyms")
      |> problem(403)
    end
  end
end
