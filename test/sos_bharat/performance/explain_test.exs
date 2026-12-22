defmodule SosBharat.Performance.ExplainTest do
  @moduledoc """
  Proof that every hot query has an index path (docs/api.md §7.3): EXPLAIN on seeded data with
  `enable_seqscan = off` must show no Seq Scan on the big tables and must use the intended
  index. Timings at full volume: `mix sos.bench` (README).
  """
  use SosBharat.DataCase, async: false
  import Ecto.Query

  alias SosBharat.{
    Admin,
    Bench,
    Commerce,
    Community,
    Explain,
    Neighbourhood,
    Repo,
    Rewards,
    Search
  }

  alias SosBharat.Accounts.User
  alias SosBharat.Safety.Sos

  @big ~w(posts catalog_items shops places sos_alerts users orders sos_events)
  @lat 26.9124
  @lng 75.7873

  setup do
    {:ok, :ok} = Repo.transaction(fn -> Bench.seed(Bench.small()) end, timeout: :infinity)

    [[uid]] =
      Repo.query!("SELECT id FROM users WHERE city = 'Jaipur' ORDER BY id DESC LIMIT 1").rows

    [[eid]] = Repo.query!("SELECT id FROM sos_events ORDER BY id DESC LIMIT 1").rows
    [[seller]] = Repo.query!("SELECT seller_id FROM orders ORDER BY id DESC LIMIT 1").rows

    %{user: Repo.get!(User, uid), event_id: eid, seller: Repo.get!(User, seller)}
  end

  defp paged(q), do: q |> order_by([r], desc: r.id) |> limit(21)

  # Asserts no Seq Scan on the big tables and that one of `wanted` (per table) is used.
  defp check(name, nodes, wanted) do
    assert Explain.seq_scans(nodes, @big) == [],
           "#{name}: Seq Scan on #{inspect(Explain.seq_scans(nodes, @big))}\n#{inspect(nodes)}"

    used = Explain.indexes(nodes)

    for alternatives <- wanted do
      assert Enum.any?(alternatives, &(&1 in used)),
             "#{name}: expected one of #{inspect(alternatives)}, plan used #{inspect(used)}"
    end

    used
  end

  test "hot queries use their indexes", %{user: user, event_id: eid, seller: seller} do
    now = DateTime.utc_now()
    kinds = ~w(post business testimonial)

    feed = [
      @lng,
      @lat,
      now,
      nil,
      nil,
      1_000_000.0,
      nil,
      nil,
      11,
      kinds,
      600,
      15_000.0,
      400,
      42,
      0.12
    ]

    feed_q = List.replace_at(feed, 3, "water")

    {:ok, search_args, _, _, _} =
      Search.nearby_args(%{"q" => "atta", "lat" => @lat, "lng" => @lng})

    nearby = [@lng, @lat, 20_000.0, nil, nil, false, nil, nil, 21, nil]
    cells = SosBharat.Geo.Cell.neighbourhood(SosBharat.Geo.Cell.of(@lat, @lng))
    stats = Neighbourhood.stat_queries(cells, DateTime.add(now, -7 * 86_400))

    cases = [
      {"feed",
       fn ->
         areas = SosBharat.Geo.Cell.within(@lat, @lng, 15_000, 5)
         Explain.nodes(Community.feed_sql(), feed ++ [areas])
       end, [~w(posts_active_area_index)]},
      {"feed search", fn -> Explain.nodes(Community.feed_filtered_sql(), feed_q) end,
       [~w(posts_active_recent_index posts_active_geo_index posts_search_index)]},
      {"neighbourhood sections",
       fn ->
         Explain.nodes(
           Neighbourhood.section_query(cells, ~w(help job offer classified request), now)
         )
       end, [~w(posts_active_cell_index posts_kind_category_index)]},
      {"nearby shops", fn -> Explain.nodes(Commerce.nearby_sql(), nearby) end,
       [~w(shops_active_geo_index)]},
      {"search shops",
       fn -> Explain.nodes(Search.shops_sql(), [@lng, @lat, 5000.0, nil, now]) end,
       [~w(shops_active_geo_index)]},
      {"search",
       fn ->
         Explain.nodes(Search.search_sql(), search_args ++ Search.shop_arrays(search_args, %{}))
       end,
       [
         ~w(catalog_items_active_shop_index catalog_items_search_index catalog_items_title_trgm_index),
         ~w(posts_active_geo_index posts_search_index posts_market_search_index)
       ]},
      {"suggest",
       fn -> Explain.nodes(Search.suggest_sql(), Search.suggest_args(@lng, @lat, "atta")) end,
       [
         ~w(shops_active_geo_index),
         ~w(catalog_items_active_shop_index catalog_items_title_trgm_index)
       ]},
      {"SOS volunteers",
       fn -> Explain.nodes(Sos.volunteer_sql(), [@lng, @lat, 3000.0, user.id, eid, 50]) end,
       [~w(places_geo_index)]},
      {"alerts list", fn -> Explain.nodes(paged(Sos.alerts_query(user, %{}))) end,
       [~w(sos_alerts_recipient_id_id_index)]},
      {"orders inbox (shop)",
       fn -> Explain.nodes(paged(Commerce.orders_query(seller, %{"role" => "shop"}))) end,
       [~w(orders_seller_id_id_index)]},
      {"orders (buyer)", fn -> Explain.nodes(paged(Commerce.orders_query(user, %{}))) end,
       [~w(orders_buyer_id_id_index)]},
      {"leaderboard city",
       fn ->
         {sql, params} = Rewards.leaderboard_query(user.id, {"city", "Jaipur", nil, nil, nil})
         Explain.nodes(sql, params)
       end, [~w(users_lower_city_index)]},
      {"leaderboard nearby",
       fn ->
         {sql, params} = Rewards.leaderboard_query(user.id, {"nearby", nil, @lng, @lat, 5000.0})
         Explain.nodes(sql, params)
       end, [~w(places_geo_index)]},
      {"neighbourhood volunteers", fn -> Explain.nodes(stats.volunteers) end,
       [~w(places_cell_index)]},
      {"neighbourhood shops", fn -> Explain.nodes(stats.shops) end, [~w(shops_cell_index)]},
      {"neighbourhood posts", fn -> Explain.nodes(stats.posts) end,
       [~w(posts_active_cell_index)]},
      {"admin users by name", fn -> Explain.nodes(paged(Admin.users_query(%{"q" => "asha"}))) end,
       [~w(users_name_trgm_index users_pkey)]},
      {"admin users by phone",
       fn -> Explain.nodes(paged(Admin.users_query(%{"q" => "0000123"}))) end,
       [~w(users_phone_trgm_index users_pkey)]},
      {"admin users by city",
       fn -> Explain.nodes(paged(Admin.users_query(%{"city" => "jaipur"}))) end,
       [~w(users_lower_city_index users_pkey)]},
      {"admin SOS list", fn -> Explain.nodes(paged(Admin.sos_query(%{"status" => "active"}))) end,
       [~w(sos_events_status_id_index sos_events_open)]}
    ]

    Explain.with_seqscan_off(fn ->
      for {name, plan, wanted} <- cases, do: check(name, plan.(), wanted)
    end)
  end

  test "country leaderboard reads users through an index when asked to", %{user: user} do
    {sql, params} = Rewards.leaderboard_query(user.id, {"country", nil, nil, nil, nil})

    Explain.with_seqscan_off(fn ->
      nodes = Explain.nodes(sql, params)

      assert Explain.seq_scans(nodes, @big) == []
    end)
  end
end
