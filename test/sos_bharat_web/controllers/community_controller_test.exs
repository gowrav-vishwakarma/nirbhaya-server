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
