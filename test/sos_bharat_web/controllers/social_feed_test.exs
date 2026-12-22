defmodule SosBharatWeb.SocialFeedTest do
  @moduledoc "Events on by default, \"I'm going\" (RSVP), and the feed's top-comment preview."
  use SosBharatWeb.ConnCase, async: false

  setup %{conn: conn} do
    SosBharat.Cache.delete({:setting, "features.post_kinds"})
    a = user(name: "Asha Sharma")
    b = user(name: "Meera Joshi")
    %{a: a, ca: auth(conn, a), cb: auth(conn, b), conn: conn}
  end

  defp params(extra),
    do: Map.merge(%{title: "Hello", body: "World", lat: base_lat(), lng: base_lng()}, extra)

  defp event(ca, details \\ %{}) do
    starts = DateTime.add(DateTime.utc_now(), 86_400)

    ca
    |> post(
      ~p"/api/v1/posts",
      params(%{
        kind: "event",
        title: "Park clean-up",
        details:
          Map.merge(
            %{starts_at: starts, ends_at: DateTime.add(starts, 7200), venue: "Park"},
            details
          )
      })
    )
    |> json_response(201)
  end

  defp feed(c, extra \\ %{}) do
    c
    |> get(~p"/api/v1/posts/feed", Map.merge(%{lat: base_lat(), lng: base_lng()}, extra))
    |> json_response(200)
    |> Map.fetch!("data")
  end

  test "anyone can post an event; it shows in the default feed", %{ca: ca, cb: cb} do
    ev = event(ca)
    assert ev["kind"] == "event" and ev["going"] == false
    assert [%{"id" => id, "going" => false}] = feed(cb)
    assert id == ev["id"]
    assert [%{"id" => ^id}] = feed(cb, %{kinds: "event"})
  end

  test "I'm going: idempotent, counted, flagged per viewer, capacity enforced",
       %{ca: ca, cb: cb, conn: conn} do
    ev = event(ca, %{capacity: 2})
    path = ~p"/api/v1/posts/#{ev["id"]}/rsvp"

    assert %{"going" => true, "rsvp_count" => 1} = cb |> put(path) |> json_response(200)
    assert %{"going" => true, "rsvp_count" => 1} = cb |> put(path) |> json_response(200)

    assert [%{"going" => true, "details" => %{"rsvp_count" => 1}}] = feed(cb)
    assert [%{"going" => false}] = feed(ca)

    assert %{"going" => true} =
             cb |> get(~p"/api/v1/posts/#{ev["id"]}") |> json_response(200)

    assert %{"rsvp_count" => 2} = ca |> put(path) |> json_response(200)
    third = auth(conn, user())
    third |> put(path) |> problem(409, "event_full")

    assert %{"going" => false, "rsvp_count" => 1} = cb |> delete(path) |> json_response(200)
    assert %{"going" => false, "rsvp_count" => 1} = cb |> delete(path) |> json_response(200)
    assert %{"rsvp_count" => 2} = third |> put(path) |> json_response(200)

    # Editing the event keeps the server-kept count.
    assert %{"details" => %{"rsvp_count" => 2}} =
             ca
             |> patch(~p"/api/v1/posts/#{ev["id"]}", %{body: "Bring gloves"})
             |> json_response(200)
  end

  test "rsvp only on events", %{ca: ca, cb: cb} do
    p = ca |> post(~p"/api/v1/posts", params(%{})) |> json_response(201)
    cb |> put(~p"/api/v1/posts/#{p["id"]}/rsvp") |> problem(422)
  end

  test "feed carries the most liked top-level comment", %{ca: ca, cb: cb} do
    p = ca |> post(~p"/api/v1/posts", params(%{})) |> json_response(201)
    quiet = ca |> post(~p"/api/v1/posts", params(%{title: "Quiet"})) |> json_response(201)
    c_path = ~p"/api/v1/posts/#{p["id"]}/comments"

    first = cb |> post(c_path, %{body: "Nice one"}) |> json_response(201)
    _newer = ca |> post(c_path, %{body: "Thanks"}) |> json_response(201)
    _reply = cb |> post(c_path, %{body: "reply", parent_id: first["id"]}) |> json_response(201)
    ca |> put(~p"/api/v1/comments/#{first["id"]}/like") |> json_response(200)

    by_id = feed(cb) |> Map.new(&{&1["id"], &1})

    assert %{"body" => "Nice one", "user" => %{"display_name" => "Meera J."}} =
             by_id[p["id"]]["top_comment"]

    assert by_id[quiet["id"]]["top_comment"] == nil
  end
end
