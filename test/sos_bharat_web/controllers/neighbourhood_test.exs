defmodule SosBharatWeb.NeighbourhoodTest do
  @moduledoc "Neighbourhood cells, typed post kinds, and volunteering at a shop."
  use SosBharatWeb.ConnCase, async: false
  import Ecto.Query

  alias SosBharat.{Repo, Settings}
  alias SosBharat.Community.Post
  alias SosBharat.Geo.Cell
  alias SosBharat.Safety.Place

  setup %{conn: conn} do
    on_exit(fn -> SosBharat.Cache.delete({:setting, "features.post_kinds"}) end)
    a = user(name: "Asha Sharma", last_seen_at: DateTime.utc_now())
    %{a: a, ca: auth(conn, a), conn: conn}
  end

  defp enable(kinds), do: Settings.put("features.post_kinds", kinds)

  defp post_params(extra) do
    Map.merge(%{title: "Hello", body: "World", lat: base_lat(), lng: base_lng()}, extra)
  end

  describe "cells" do
    test "generated cell columns match Geo.Cell", %{a: a, ca: ca} do
      here = Cell.of(base_lat(), base_lng())
      p = place(a)
      assert Repo.get!(Place, p.id).cell == here
      assert p.cell == here

      e = sos_event(a)
      assert Repo.get!(SosBharat.Safety.SosEvent, e.id).cell == here

      post = ca |> post(~p"/api/v1/posts", post_params(%{})) |> json_response(201)
      assert Repo.get!(Post, post["id"]).cell == here

      ca
      |> put(~p"/api/v1/me/shop", %{
        name: "Chai",
        category: "beverages",
        lat: base_lat() + 0.02,
        lng: base_lng()
      })
      |> json_response(200)

      assert Repo.get_by!(SosBharat.Commerce.Shop, user_id: a.id).cell ==
               Cell.of(base_lat() + 0.02, base_lng())
    end

    test "home_cell and /me/neighbourhood", %{a: a, ca: ca, conn: conn} do
      ca |> get(~p"/api/v1/me/neighbourhood") |> problem(422, "home_place_required")
      assert %{"home_cell" => nil} = ca |> get(~p"/api/v1/me") |> json_response(200)

      place(a)
      # A neighbour (active volunteer) and a stale one.
      place(user(last_seen_at: DateTime.utc_now()), 0.003, 0.0)
      place(user(last_seen_at: DateTime.add(DateTime.utc_now(), -30 * 86_400)), 0.003, 0.0)
      ca |> post(~p"/api/v1/posts", post_params(%{})) |> json_response(201)

      here = Cell.of(base_lat(), base_lng())
      assert %{"home_cell" => ^here} = ca |> get(~p"/api/v1/me") |> json_response(200)

      n = ca |> get(~p"/api/v1/me/neighbourhood") |> json_response(200)
      assert n["cell"] == here
      assert n["cells"] == Cell.neighbourhood(here)
      assert n["stats"] == %{"volunteers_active_7d" => 2, "shops" => 0, "posts_7d" => 1}

      far =
        ca |> get(~p"/api/v1/me/neighbourhood", %{lat: 28.61, lng: 77.2}) |> json_response(200)

      assert far["stats"]["posts_7d"] == 0
      conn |> get(~p"/api/v1/me/neighbourhood") |> problem(401)
    end
  end

  describe "typed post kinds" do
    test "new kinds are gated by features.post_kinds", %{ca: ca} do
      job = %{
        category: "driver",
        type: "full_time",
        pay_amount_paise: 1_500_000,
        pay_period: "month"
      }

      # Admins can switch kinds off; v3.0 enables job, help, classified, offer, request, event by default.
      enable([])

      ca
      |> post(~p"/api/v1/posts", post_params(%{kind: "job", details: job}))
      |> problem(422, "kind_not_enabled")

      ca |> post(~p"/api/v1/posts", post_params(%{kind: "spaceship"})) |> problem(422)

      enable(["job"])

      p =
        ca
        |> post(~p"/api/v1/posts", post_params(%{kind: "job", details: job}))
        |> json_response(201)

      assert p["kind"] == "job"
      assert p["details"]["category"] == "driver" and p["details"]["pay_period"] == "month"
      {:ok, exp, _} = DateTime.from_iso8601(p["expires_at"])
      assert DateTime.diff(exp, DateTime.utc_now()) in (29 * 86_400)..(30 * 86_400)

      # Still gated for other kinds.
      ca
      |> post(~p"/api/v1/posts", post_params(%{kind: "alert", details: %{category: "power_cut"}}))
      |> problem(422, "kind_not_enabled")
    end

    test "details are validated per kind", %{ca: ca} do
      enable(~w(job help classified alert event offer))

      body =
        ca
        |> post(
          ~p"/api/v1/posts",
          post_params(%{
            kind: "job",
            details: %{category: "astronaut", type: "gig", pay_period: "day"}
          })
        )
        |> problem(422)

      assert body["errors"]["details.category"]
      assert body["errors"]["details.pay_amount_paise"]

      body =
        ca
        |> post(
          ~p"/api/v1/posts",
          post_params(%{kind: "help", details: %{category: "blood", urgency: "high"}})
        )
        |> problem(422)

      assert body["errors"]["details.blood_group"]

      assert %{"details" => %{"blood_group" => "O+"}} =
               ca
               |> post(
                 ~p"/api/v1/posts",
                 post_params(%{
                   kind: "help",
                   details: %{category: "blood", urgency: "high", blood_group: "O+"}
                 })
               )
               |> json_response(201)

      ca
      |> post(
        ~p"/api/v1/posts",
        post_params(%{kind: "classified", details: %{mode: "give", price_paise: 100}})
      )
      |> problem(422)

      # Server-side counters can't be set by the client; alerts expire in 6-24 h.
      a =
        ca
        |> post(
          ~p"/api/v1/posts",
          post_params(%{
            kind: "alert",
            details: %{category: "power_cut", confirmations: 99, expires_in_hours: 6}
          })
        )
        |> json_response(201)

      assert a["details"] == %{"category" => "power_cut", "confirmations" => 0}
      {:ok, exp, _} = DateTime.from_iso8601(a["expires_at"])
      assert_in_delta DateTime.diff(exp, DateTime.utc_now()), 6 * 3600, 60

      ca
      |> post(
        ~p"/api/v1/posts",
        post_params(%{kind: "alert", details: %{category: "power_cut", expires_in_hours: 48}})
      )
      |> problem(422)

      starts = DateTime.add(DateTime.utc_now(), 86_400)

      ca
      |> post(
        ~p"/api/v1/posts",
        post_params(%{
          kind: "event",
          details: %{starts_at: starts, ends_at: DateTime.add(starts, -60), venue: "Park"}
        })
      )
      |> problem(422)

      ev =
        ca
        |> post(
          ~p"/api/v1/posts",
          post_params(%{
            kind: "event",
            details: %{starts_at: starts, ends_at: DateTime.add(starts, 7200), venue: "Park"}
          })
        )
        |> json_response(201)

      assert ev["details"]["rsvp_count"] == 0

      # Offers need my own active shop.
      ca
      |> post(
        ~p"/api/v1/posts",
        post_params(%{kind: "offer", details: %{valid_until: starts, shop_id: 0}})
      )
      |> problem(422)

      shop =
        ca
        |> put(~p"/api/v1/me/shop", %{
          name: "Chai",
          category: "beverages",
          lat: base_lat(),
          lng: base_lng()
        })
        |> json_response(200)

      o =
        ca
        |> post(
          ~p"/api/v1/posts",
          post_params(%{kind: "offer", details: %{valid_until: starts, shop_id: shop["id"]}})
        )
        |> json_response(201)

      assert o["shop_id"] == shop["id"] and o["details"]["valid_until"]
      refute Map.has_key?(o["details"], "shop_id")

      # Updating details keeps the server-side counters.
      Repo.update_all(from(p in Post, where: p.id == ^a["id"]),
        set: [details: %{"category" => "power_cut", "confirmations" => 3}]
      )

      assert %{"details" => %{"category" => "scam", "confirmations" => 3}} =
               ca
               |> patch(~p"/api/v1/posts/#{a["id"]}", %{details: %{category: "scam"}})
               |> json_response(200)
    end

    test "feed kinds filter, expired posts hidden, unknown kinds returned safely", %{ca: ca} do
      enable(~w(alert))
      plain = ca |> post(~p"/api/v1/posts", post_params(%{})) |> json_response(201)

      alert =
        ca
        |> post(~p"/api/v1/posts", post_params(%{kind: "alert", details: %{category: "scam"}}))
        |> json_response(201)

      ids = fn params ->
        ca
        |> get(~p"/api/v1/posts/feed", params)
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])
      end

      # One feed (§9.6): the default shows plain posts and every enabled typed kind.
      assert Enum.sort(ids.(%{})) == Enum.sort([plain["id"], alert["id"]])
      assert ids.(%{kinds: "post"}) == [plain["id"]]
      assert ids.(%{kinds: "alert"}) == [alert["id"]]
      assert Enum.sort(ids.(%{kinds: "post,alert"})) == Enum.sort([plain["id"], alert["id"]])
      ca |> get(~p"/api/v1/posts/feed", %{kinds: "post,nope"}) |> problem(422)

      Repo.update_all(from(p in Post, where: p.id == ^alert["id"]),
        set: [expires_at: DateTime.add(DateTime.utc_now(), -60)]
      )

      assert ids.(%{kinds: "alert"}) == []

      # Still readable directly, with kind and details.
      assert %{"kind" => "alert", "details" => %{"category" => "scam"}} =
               ca |> get(~p"/api/v1/posts/#{alert["id"]}") |> json_response(200)
    end
  end

  describe "volunteering at a shop" do
    test "a volunteer place may sit exactly at my shop", %{ca: ca} do
      ca
      |> put(~p"/api/v1/me/shop", %{
        name: "Chai",
        category: "beverages",
        lat: base_lat(),
        lng: base_lng()
      })
      |> json_response(200)

      ca
      |> post(~p"/api/v1/me/places", %{name: "Shop", lat: base_lat(), lng: base_lng()})
      |> json_response(201)
    end

    test "also_volunteer_here follows the place rules and never blocks the shop", %{
      a: a,
      ca: ca,
      conn: conn
    } do
      s =
        ca
        |> put(~p"/api/v1/me/shop", %{
          name: "Chai",
          category: "beverages",
          lat: base_lat(),
          lng: base_lng(),
          also_volunteer_here: true
        })
        |> json_response(200)

      assert %{"created" => true, "place_id" => pid} = s["volunteer_place"]
      assert %Place{name: "Chai (shop)", kind: "volunteer"} = Repo.get!(Place, pid)

      # Again: a place is already there.
      assert %{"volunteer_place" => %{"created" => false, "code" => "place_too_close"}} =
               ca
               |> put(~p"/api/v1/me/shop", %{description: "x", also_volunteer_here: true})
               |> json_response(200)

      refute Map.has_key?(
               ca |> put(~p"/api/v1/me/shop", %{description: "y"}) |> json_response(200),
               "volunteer_place"
             )

      b = user()
      for d <- [0.01, 0.02, 0.03], do: place(b, d, 0.0)

      assert %{
               "name" => "B shop",
               "volunteer_place" => %{"created" => false, "code" => "place_limit"}
             } =
               conn
               |> auth(b)
               |> put(~p"/api/v1/me/shop", %{
                 name: "B shop",
                 category: "beverages",
                 lat: base_lat(),
                 lng: base_lng(),
                 also_volunteer_here: "true"
               })
               |> json_response(200)

      assert Repo.aggregate(from(p in Place, where: p.user_id == ^a.id), :count) == 1
    end

    test "migration rule: volunteers' business places become volunteer places when allowed" do
      ok = user(is_volunteer: true)
      near = user(is_volunteer: true)
      off = user(is_volunteer: false)
      place(near, 0.002, 0.0)

      business = fn u ->
        Repo.insert!(%Place{
          user_id: u.id,
          name: "Biz",
          kind: "business",
          geo: SosBharat.Geo.point(base_lat(), base_lng())
        })
      end

      [b1, b2, b3] = Enum.map([ok, near, off], business)
      Repo.query!(SosBharat.Safety.business_places_to_volunteer_sql())

      assert %Place{kind: "volunteer", name: "Biz (shop)"} = Repo.get!(Place, b1.id)
      assert Repo.get!(Place, b2.id).kind == "business"
      assert Repo.get!(Place, b3.id).kind == "business"
    end
  end

  describe "home sections (§9.3)" do
    test "latest 3 per typed kind, new shops, nothing far away or expired; minors get no jobs",
         %{a: a, conn: conn} do
      enable(~w(job help offer))
      for i <- 1..4, do: post_row(a, 0.001, %{kind: "help", title: "Help #{i}"})
      post_row(a, 0.001, %{kind: "job", title: "Driver needed"})
      post_row(a, 0.001, %{kind: "post", title: "Plain post"})

      post_row(a, 0.001, %{
        kind: "offer",
        title: "Old offer",
        expires_at: DateTime.add(DateTime.utc_now(), -60)
      })

      post_row(a, 5.0, %{kind: "help", title: "Far away"})
      shop(user(), 0.001)

      n =
        auth(conn, a)
        |> get(~p"/api/v1/me/neighbourhood", %{lat: base_lat(), lng: base_lng()})
        |> json_response(200)

      sec = n["sections"]
      assert Enum.map(sec["help"], & &1["title"]) == ["Help 4", "Help 3", "Help 2"]
      assert [%{"title" => "Driver needed"}] = sec["job"]
      assert sec["offer"] == []
      assert [_] = sec["shops_new"]
      refute Map.has_key?(sec, "post")

      kid = user(age_group: "girl_13_18")

      kn =
        auth(conn, kid)
        |> get(~p"/api/v1/me/neighbourhood", %{lat: base_lat(), lng: base_lng()})
        |> json_response(200)

      refute Map.has_key?(kn["sections"], "job")
      assert length(kn["sections"]["help"]) == 3
    end
  end
end
