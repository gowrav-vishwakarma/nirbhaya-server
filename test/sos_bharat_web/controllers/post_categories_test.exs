defmodule SosBharatWeb.PostCategoriesTest do
  @moduledoc "§9.1–9.2: categories as data, review holds, minors, and contacting the author directly."
  use SosBharatWeb.ConnCase, async: false

  alias SosBharat.{Repo, Settings}
  alias SosBharat.Community.{ModerationLists, Post}

  setup %{conn: conn} do
    on_exit(fn ->
      SosBharat.Cache.delete({:setting, "features.post_kinds"})
      SosBharat.Cache.delete(:banned_phrases)

      for k <- ~w(job help) do
        SosBharat.Cache.delete({:post_categories, k})
        SosBharat.Cache.delete({:post_category_labels, k})
      end
    end)

    Settings.put("features.post_kinds", ~w(job help classified offer request))
    author = user(name: "Asha Sharma", phone: "+919800011111")

    %{
      conn: conn,
      author: author,
      ca: auth(conn, author),
      co: auth(conn, user(name: "Meera Joshi"))
    }
  end

  defp new_post(ca, kind, extra \\ %{}) do
    details =
      case kind do
        "job" ->
          %{
            category: "driver",
            type: "full_time",
            pay_amount_paise: 1_500_000,
            pay_period: "month"
          }

        "help" ->
          %{category: "ride", urgency: "normal"}
      end

    post(
      ca,
      ~p"/api/v1/posts",
      Map.merge(
        %{
          kind: kind,
          title: "A #{kind} post",
          body: "Near Vaishali Nagar",
          lat: base_lat(),
          lng: base_lng(),
          details: details
        },
        extra
      )
    )
  end

  test "public category list, with inactive ones marked; posts must use an active key", %{
    ca: ca,
    conn: conn
  } do
    help = get(conn, ~p"/api/v1/posts/categories", %{kind: "help"}) |> json_response(200)
    assert Enum.any?(help["data"], &(&1["key"] == "blood" and &1["names"]["hi"] != nil))
    get(conn, ~p"/api/v1/posts/categories", %{kind: "classified"}) |> problem(422)

    {:ok, _} =
      Repo.get_by!(SosBharat.Community.Category, kind: "help", key: "pet")
      |> ModerationLists.update_category(%{"active" => false})

    pub = get(conn, ~p"/api/v1/posts/categories", %{kind: "help"}) |> json_response(200)
    assert %{"active" => false} = Enum.find(pub["data"], &(&1["key"] == "pet"))

    new_post(ca, "help", %{details: %{category: "pet", urgency: "low"}}) |> problem(422)
    new_post(ca, "help", %{details: %{category: "nope", urgency: "low"}}) |> problem(422)
  end

  test "a job with a banned phrase waits for review and is hidden from others", %{ca: ca, co: co} do
    {:ok, _} = ModerationLists.create_phrase(%{"phrase" => "registration fee"})

    held =
      new_post(ca, "job", %{body: "Pay a Registration   FEE of 999"}) |> json_response(201)

    assert held["status"] == "pending_review"
    assert Repo.get!(Post, held["id"]).review_reason == "banned_phrase: registration fee"
    get(co, ~p"/api/v1/posts/#{held["id"]}") |> problem(404)
    assert get(ca, ~p"/api/v1/posts/#{held["id"]}") |> json_response(200)

    # other kinds are not checked
    assert new_post(ca, "help", %{body: "registration fee"})
           |> json_response(201)
           |> Map.get("status") ==
             "active"
  end

  test "feed category filter matches a job/help post's own category", %{ca: ca, co: co} do
    driver = new_post(ca, "job") |> json_response(201)
    ride = new_post(ca, "help") |> json_response(201)

    ids = fn kinds, category ->
      co
      |> get(~p"/api/v1/posts/feed", %{
        lat: base_lat(),
        lng: base_lng(),
        kinds: kinds,
        category: category
      })
      |> json_response(200)
      |> Map.fetch!("data")
      |> Enum.map(& &1["id"])
    end

    assert driver["id"] in ids.("job", "driver")
    refute driver["id"] in ids.("job", "cook")
    assert ride["id"] in ids.("help", "ride")
  end

  test "three reports hold a post for review", %{ca: ca, conn: conn} do
    p = new_post(ca, "help") |> json_response(201)

    for _ <- 1..3 do
      auth(conn, user())
      |> post(~p"/api/v1/posts/#{p["id"]}/report", %{reason: "Looks like a scam"})
      |> response(204)
    end

    assert %Post{status: "pending_review", review_reason: "reports"} = Repo.get!(Post, p["id"])
  end

  test "show my number: Call/WhatsApp only when the author opts in", %{ca: ca, co: co} do
    plain = new_post(ca, "job") |> json_response(201)
    assert plain["show_phone"] == false
    assert plain["contact_phone"] == nil

    assert get(co, ~p"/api/v1/posts/#{plain["id"]}")
           |> json_response(200)
           |> Map.get("contact_phone") == nil

    open = new_post(ca, "job", %{show_phone: true}) |> json_response(201)
    seen = get(co, ~p"/api/v1/posts/#{open["id"]}") |> json_response(200)
    assert seen["contact_phone"] == "+919800011111"

    # turned off later
    off = patch(ca, ~p"/api/v1/posts/#{open["id"]}", %{show_phone: false}) |> json_response(200)
    assert off["contact_phone"] == nil

    # the feed carries it too
    patch(ca, ~p"/api/v1/posts/#{open["id"]}", %{show_phone: true}) |> json_response(200)

    feed =
      co
      |> get(~p"/api/v1/posts/feed", %{lat: base_lat(), lng: base_lng(), kinds: "job"})
      |> json_response(200)

    assert Enum.any?(
             feed["data"],
             &(&1["id"] == open["id"] and &1["contact_phone"] == "+919800011111")
           )
  end

  test "minors: no job posts in their feed, no phone on their posts", %{ca: ca, conn: conn} do
    job = new_post(ca, "job") |> json_response(201)
    kid = auth(conn, user(age_group: "girl_13_18"))

    feed =
      kid
      |> get(~p"/api/v1/posts/feed", %{lat: base_lat(), lng: base_lng()})
      |> json_response(200)

    refute Enum.any?(feed["data"], &(&1["id"] == job["id"]))
    new_post(kid, "help", %{show_phone: true}) |> problem(422)
    assert new_post(kid, "help") |> json_response(201)
  end

  test "the author marks a post done; others can't", %{ca: ca, co: co} do
    p = new_post(ca, "help") |> json_response(201)
    post(co, ~p"/api/v1/posts/#{p["id"]}/close") |> problem(403)

    assert %{"status" => "closed"} =
             post(ca, ~p"/api/v1/posts/#{p["id"]}/close") |> json_response(200)

    post(ca, ~p"/api/v1/posts/#{p["id"]}/close") |> problem(422, "not_open")
  end
end
