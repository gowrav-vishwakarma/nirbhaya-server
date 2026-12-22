defmodule SosBharatWeb.CommunityControllerTest do
  use SosBharatWeb.ConnCase, async: false

  setup %{conn: conn} do
    a = user(name: "A")
    b = user(name: "B")
    %{a: a, b: b, ca: auth(conn, a), cb: auth(conn, b), conn: conn}
  end

  defp post_params(extra \\ %{}),
    do:
      Map.merge(
        %{
          kind: "post",
          title: "Street light broken",
          body: "Near the market gate, please fix",
          lat: base_lat(),
          lng: base_lng(),
          show_location: true,
          tags: ["safety"]
        },
        extra
      )

  test "create, feed, search, show, update, delete", %{conn: conn, ca: ca, cb: cb} do
    p = ca |> post(~p"/api/v1/posts", post_params()) |> json_response(201)
    assert p["location"]["lat"] == Float.round(base_lat(), 3)

    hidden =
      ca
      |> post(~p"/api/v1/posts", post_params(%{show_location: false, title: "Other"}))
      |> json_response(201)

    assert hidden["location"] == nil

    feed =
      cb |> get(~p"/api/v1/posts/feed", %{lat: base_lat(), lng: base_lng()}) |> json_response(200)

    assert length(feed["data"]) == 2
    assert Map.has_key?(feed, "next_cursor")

    found = cb |> get(~p"/api/v1/posts/feed", %{q: "market light"}) |> json_response(200)
    assert [%{"id" => id}] = found["data"]
    assert id == p["id"]

    # Public share link.
    assert %{"id" => _} = conn |> get(~p"/api/v1/posts/#{p["id"]}") |> json_response(200)

    cb |> patch(~p"/api/v1/posts/#{p["id"]}", %{title: "hijack"}) |> problem(403)
    cb |> delete(~p"/api/v1/posts/#{p["id"]}") |> problem(403)

    assert %{"title" => "Fixed"} =
             ca |> patch(~p"/api/v1/posts/#{p["id"]}", %{title: "Fixed"}) |> json_response(200)

    assert ca |> delete(~p"/api/v1/posts/#{p["id"]}") |> response(204)
    conn |> get(~p"/api/v1/posts/#{p["id"]}") |> problem(404)
  end

  test "editing keeps the photos named in media_urls and adds new ones after them", %{ca: ca} do
    upload = fn ->
      ca
      |> post(~p"/api/v1/uploads", %{purpose: "post", content_type: "image/jpeg", size: 2000})
      |> json_response(201)
      |> Map.fetch!("upload_id")
    end

    video = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"

    p =
      ca
      |> post(
        ~p"/api/v1/posts",
        post_params(%{upload_ids: [upload.(), upload.()], video_url: video})
      )
      |> json_response(201)

    assert [one, two] = p["media_urls"]
    edit = fn params -> ca |> patch(~p"/api/v1/posts/#{p["id"]}", params) end

    # Only the text changes: photos and video stay.
    same = edit.(%{title: "Fixed", media_urls: [one, two], upload_ids: []}) |> json_response(200)
    assert same["media_urls"] == [one, two]
    assert same["video_url"]

    # First photo and the video removed, one photo added.
    changed =
      edit.(%{media_urls: [two], upload_ids: [upload.()], video_url: nil}) |> json_response(200)

    assert [^two, three] = changed["media_urls"]
    refute three in [one, two]
    assert changed["video_url"] == nil

    # Someone else's address can't be added, and four is the most.
    foreign = edit.(%{media_urls: [two, "https://evil.example/x.jpg"]}) |> json_response(200)
    assert foreign["media_urls"] == [two]
    edit.(%{media_urls: [two], upload_ids: for(_ <- 1..4, do: upload.())}) |> problem(422)
  end

  test "422 and business posts need a business", %{ca: ca} do
    ca
    |> post(~p"/api/v1/posts", post_params(%{title: String.duplicate("x", 201)}))
    |> problem(422)

    ca |> post(~p"/api/v1/posts", post_params(%{kind: "business"})) |> problem(422)
    ca |> post(~p"/api/v1/posts", post_params(%{upload_ids: [1, 2, 3, 4, 5]})) |> problem(422)
  end

  test "daily post limit", %{a: a, ca: ca} do
    Repo.update!(Ecto.Changeset.change(a, daily_post_limit: 1))
    ca |> post(~p"/api/v1/posts", post_params()) |> json_response(201)
    ca |> post(~p"/api/v1/posts", post_params()) |> problem(429, "daily_limit")
  end

  test "under-13 users can't use the community", %{conn: conn} do
    kid = user(age_group: "under_13")
    auth(conn, kid) |> get(~p"/api/v1/posts/feed") |> problem(403)
    auth(conn, kid) |> post(~p"/api/v1/posts", post_params()) |> problem(403)
  end

  test "likes are idempotent; comments and replies", %{a: a, ca: ca, cb: cb} do
    p = ca |> post(~p"/api/v1/posts", post_params()) |> json_response(201)

    assert %{"likes_count" => 1} =
             cb |> put(~p"/api/v1/posts/#{p["id"]}/like") |> json_response(200)

    assert %{"likes_count" => 1} =
             cb |> put(~p"/api/v1/posts/#{p["id"]}/like") |> json_response(200)

    assert [%{"user" => %{"display_name" => "B"}}] =
             ca
             |> get(~p"/api/v1/posts/#{p["id"]}/likes")
             |> json_response(200)
             |> Map.fetch!("data")

    assert %{"likes_count" => 0} =
             cb |> delete(~p"/api/v1/posts/#{p["id"]}/like") |> json_response(200)

    c = cb |> post(~p"/api/v1/posts/#{p["id"]}/comments", %{body: "On it"}) |> json_response(201)

    r =
      ca
      |> post(~p"/api/v1/posts/#{p["id"]}/comments", %{body: "Thanks", parent_id: c["id"]})
      |> json_response(201)

    # Only one level of replies.
    cb
    |> post(~p"/api/v1/posts/#{p["id"]}/comments", %{body: "x", parent_id: r["id"]})
    |> problem(422)

    cb |> post(~p"/api/v1/posts/#{p["id"]}/comments", %{body: ""}) |> problem(422)
    assert cb |> put(~p"/api/v1/comments/#{c["id"]}/like") |> json_response(200)

    # The heart stays filled for the one who liked it, only for them.
    path = ~p"/api/v1/posts/#{c["post_id"]}/comments"
    liked = fn conn -> for x <- json_response(get(conn, path), 200)["data"], do: x["liked"] end
    assert true in liked.(cb)
    refute true in liked.(ca)

    assert ca
           |> get(~p"/api/v1/posts/#{p["id"]}/comments")
           |> json_response(200)
           |> Map.fetch!("data")
           |> length() >= 1

    # Someone else can't delete B's comment, the post owner (A) can.
    stranger = auth(build_conn(), user())
    stranger |> delete(~p"/api/v1/comments/#{c["id"]}") |> problem(403)
    assert ca |> delete(~p"/api/v1/comments/#{c["id"]}") |> response(204)
    assert Repo.reload(a)
  end

  test "share and report", %{ca: ca, cb: cb} do
    p = ca |> post(~p"/api/v1/posts", post_params()) |> json_response(201)
    assert %{"url" => url} = cb |> post(~p"/api/v1/posts/#{p["id"]}/share") |> json_response(200)
    assert url =~ "#{p["id"]}"
    assert cb |> post(~p"/api/v1/posts/#{p["id"]}/report", %{reason: "spam"}) |> response(204)
    assert cb |> post(~p"/api/v1/posts/#{p["id"]}/report", %{reason: "spam"}) |> response(204)
    assert Repo.get!(SosBharat.Community.Post, p["id"]).reports_count == 1
  end

  test "business posts link to my shop", %{ca: ca} do
    ca
    |> put(~p"/api/v1/me/shop", %{
      name: "Chai Point",
      category: "beverages",
      whatsapp: "9876543210",
      lat: base_lat(),
      lng: base_lng()
    })
    |> json_response(200)

    p = ca |> post(~p"/api/v1/posts", post_params(%{kind: "business"})) |> json_response(201)
    assert p["shop_id"]
    assert p["business_category"] == "beverages"
    # Showcase-only shop: the number stays private (§5.1)...
    assert p["whatsapp"] == nil

    # ...until online orders are on (acknowledged); existing posts follow the shop.
    ca
    |> patch(~p"/api/v1/me/shop/status", %{accepting_orders: true, ack_whatsapp_orders: true})
    |> json_response(200)

    assert ca |> get(~p"/api/v1/posts/#{p["id"]}") |> json_response(200) |> Map.get("whatsapp") ==
             "+919876543210"
  end

  test "the plain feed picks the same posts as the full search around me", %{a: a} do
    # In every direction, around the 15 km edge, old and new, open and expired.
    for dy <- -4..4, dx <- -4..4, age <- [1, 45] do
      post_row(a, 0.0, %{
        geo: SosBharat.Geo.point(base_lat() + dy * 0.036, base_lng() + dx * 0.041),
        inserted_at: DateTime.add(DateTime.utc_now(), -age * 86_400 - abs(dy * 10 + dx), :second),
        expires_at: if(dx == 2, do: DateTime.add(DateTime.utc_now(), dy * 60 - 30, :second))
      })
    end

    args =
      [base_lng(), base_lat(), DateTime.utc_now(), nil, nil, 1_000_000.0, nil, nil, 500] ++
        [~w(post), 600, 15_000.0, 400, 7, 0.0]

    areas = SosBharat.Geo.Cell.within(base_lat(), base_lng(), 15_000, 5)
    new = Repo.query!(SosBharat.Community.feed_sql(), args ++ [areas]).rows
    old = Repo.query!(SosBharat.Community.feed_filtered_sql(), args).rows
    assert length(new) > 100
    # (An old post right on the edge may differ: the new query measures on a sphere, ±0.3%.)
    assert new == old
  end

  test "a quiet village keeps its place next to a busy town", %{a: a, cb: cb} do
    now = DateTime.utc_now()
    village = SosBharat.Geo.point(base_lat() + 0.1, base_lng())

    old =
      post_row(a, 0.0, %{
        geo: village,
        title: "Village well",
        inserted_at: DateTime.add(now, -40 * 86_400)
      })

    rows =
      for i <- 1..700 do
        at = DateTime.add(now, -i)

        %{
          user_id: a.id,
          kind: "post",
          title: "Town #{i}",
          body: "x",
          geo: SosBharat.Geo.point(base_lat(), base_lng()),
          status: "active",
          inserted_at: at,
          updated_at: at
        }
      end

    Repo.insert_all(SosBharat.Community.Post, rows)

    pages =
      Stream.unfold(%{lat: base_lat() + 0.1, lng: base_lng(), limit: 50}, fn
        nil ->
          nil

        params ->
          page = cb |> get(~p"/api/v1/posts/feed", params) |> json_response(200)
          {page["data"], page["next_cursor"] && Map.put(params, :cursor, page["next_cursor"])}
      end)

    ids = pages |> Enum.to_list() |> List.flatten() |> Enum.map(& &1["id"])
    assert old.id in ids
    assert ids == Enum.uniq(ids)
  end

  test "a small town in one area keeps all its old posts", %{a: a, cb: cb} do
    town =
      for i <- 1..100 do
        post_row(a, 0.0, %{inserted_at: DateTime.add(DateTime.utc_now(), -60 * 86_400 - i)}).id
      end

    ids =
      Stream.unfold(%{lat: base_lat(), lng: base_lng(), limit: 50}, fn
        nil ->
          nil

        params ->
          page = cb |> get(~p"/api/v1/posts/feed", params) |> json_response(200)
          {page["data"], page["next_cursor"] && Map.put(params, :cursor, page["next_cursor"])}
      end)
      |> Enum.flat_map(& &1)
      |> Enum.map(& &1["id"])

    assert town -- ids == []
    assert ids == Enum.uniq(ids)
  end

  test "feed.shuffle varies the order between refreshes; paging within one refresh stays exact",
       %{a: a, cb: cb} do
    on_exit(fn -> SosBharat.Cache.delete({:setting, "feed.shuffle"}) end)
    for i <- 1..24, do: post_row(a, i * 0.0005)
    at = %{lat: base_lat(), lng: base_lng()}

    page = fn extra ->
      cb |> get(~p"/api/v1/posts/feed", Map.merge(at, extra)) |> json_response(200)
    end

    order = fn -> page.(%{limit: 24})["data"] |> Enum.map(& &1["id"]) end

    {:ok, _} = SosBharat.Settings.put("feed.shuffle", 0)
    assert order.() == order.()

    {:ok, _} = SosBharat.Settings.put("feed.shuffle", 0.5)
    orders = for _ <- 1..6, do: order.()
    assert length(Enum.uniq(orders)) > 1

    ids =
      Stream.unfold(%{limit: 5}, fn
        nil ->
          nil

        params ->
          body = page.(params)
          next = body["next_cursor"] && %{limit: 5, cursor: body["next_cursor"]}
          {Enum.map(body["data"], & &1["id"]), next}
      end)
      |> Enum.concat()

    assert length(ids) == 24
    assert length(Enum.uniq(ids)) == 24
  end
end
