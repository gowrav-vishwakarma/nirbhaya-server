defmodule SosBharat.Bench do
  @moduledoc """
  Synthetic data and timings for the hot queries (docs/api.md §7.3).

  `seed/1` inserts users, volunteer places, shops, catalog items, posts, SOS events and alerts,
  orders, referrals and activity days around five cities with set-based SQL (seconds, not
  minutes). The EXPLAIN tests use it at a small scale; `mix sos.bench_seed` at full scale in
  the separate `sosbharat_bench` database. `run/1` times each hot query (`mix sos.bench`).
  """
  alias SosBharat.Repo

  @cities [
    {"Jaipur", "Rajasthan", 26.9124, 75.7873},
    {"Delhi", "Delhi", 28.6139, 77.2090},
    {"Mumbai", "Maharashtra", 19.0760, 72.8777},
    {"Bengaluru", "Karnataka", 12.9716, 77.5946},
    {"Ahmedabad", "Gujarat", 23.0225, 72.5714}
  ]

  @full %{
    users: 50_000,
    places: 100_000,
    shops: 5_000,
    items: 200_000,
    posts: 200_000,
    sos_events: 5_000,
    alerts: 100_000,
    orders: 50_000,
    referrals: 20_000,
    activity_days: 300_000
  }

  @small %{
    users: 300,
    places: 600,
    shops: 60,
    items: 1_200,
    posts: 1_200,
    sos_events: 20,
    alerts: 400,
    orders: 200,
    referrals: 50,
    activity_days: 900
  }

  def full, do: @full
  def small, do: @small
  def cities, do: @cities

  @products ~w(Atta Basmati\ Rice Toor\ Dal Sugar Salt Sunflower\ Oil Milk Curd Paneer Bread Eggs Tea
    Coffee Biscuits Soap Shampoo Toothpaste Detergent Garam\ Masala Turmeric School\ Shoes Slippers
    Notebook Pen Battery LED\ Bulb Paracetamol Cough\ Syrup Bandage Sanitizer Ghee Poha Besan Jaggery
    Namkeen Chocolate Noodles Ketchup Honey Onion Potato Tomato Banana Apple Mango Pickle Papad)

  @brands ~w(Aashirvaad Tata Amul Fortune Patanjali Britannia Parle Dabur Everest MDH Bata Classmate
    Philips Haldiram Nestle Local Fresh Organic Desi Mother)

  @sizes ["500g", "1kg", "5kg", "100ml", "1L", "pack of 6", "", "200g", "2kg", "10 pcs"]

  @shop_words ~w(Sharma Gupta Patel Shree Ganesh Laxmi Balaji Krishna Sai New Royal City Jai Om)
  @shop_types ~w(Kirana General\ Store Medicos Dairy Footwear Stationers Electricals Bakery Sweets
    Provision\ Store Fruits Vegetables Supermarket Mart)
  @categories ~w(grocery pharmacy dairy footwear stationery electrical bakery sweets fruits_vegetables)

  @doc "Inserts `counts` rows (see `full/0`). Run inside a transaction (uses temp tables)."
  # sobelow_skip ["SQL.Query"]
  def seed(counts) do
    q = fn sql, params -> Repo.query!(sql, params, timeout: :infinity) end
    q.("SELECT setseed(0.42)", [])

    city_arr = "ARRAY[" <> Enum.map_join(@cities, ",", fn {n, _, _, _} -> "'#{n}'" end) <> "]"
    state_arr = "ARRAY[" <> Enum.map_join(@cities, ",", fn {_, s, _, _} -> "'#{s}'" end) <> "]"
    lat_arr = "ARRAY[" <> Enum.map_join(@cities, ",", &"#{elem(&1, 2)}") <> "]::float8[]"
    lng_arr = "ARRAY[" <> Enum.map_join(@cities, ",", &"#{elem(&1, 3)}") <> "]::float8[]"

    # A point within ~15 km of city number `c` (1-based).
    pt = fn c ->
      "ST_SetSRID(ST_MakePoint((#{lng_arr})[#{c}] + (random() - 0.5) * 0.28, (#{lat_arr})[#{c}] + (random() - 0.5) * 0.27), 4326)::geography"
    end

    run = System.unique_integer([:positive]) |> rem(1_000_000)
    tag = "B" <> String.pad_leading(Integer.to_string(run), 6, "0")

    q.("CREATE TEMP TABLE bu (i int PRIMARY KEY, id bigint) ON COMMIT DROP", [])
    q.("CREATE TEMP TABLE bs (i int PRIMARY KEY, id bigint, user_id bigint) ON COMMIT DROP", [])
    q.("CREATE TEMP TABLE be (i int PRIMARY KEY, id bigint) ON COMMIT DROP", [])

    q.(
      """
      WITH ins AS (
        INSERT INTO users (phone, sos_id, name, age_group, city, state, is_volunteer, status,
                           last_seen_at, points, inserted_at, updated_at)
        SELECT '+91' || $2 || lpad(g::text, 7, '0'), $2 || lpad(g::text, 7, '0'),
               (ARRAY['Asha','Ravi','Meera','Arjun','Kavita','Imran','Priya','Suresh'])[1 + g % 8]
                 || ' ' || (ARRAY['Sharma','Patel','Khan','Singh','Iyer','Das'])[1 + g % 6],
               'woman_18_35', (#{city_arr})[1 + g % 5], (#{state_arr})[1 + g % 5],
               g % 3 <> 0, CASE WHEN g % 97 = 0 THEN 'blocked' ELSE 'active' END,
               now() - random() * interval '20 days', (g % 500), now(), now()
        FROM generate_series(1, $1) g
        RETURNING id
      )
      INSERT INTO bu SELECT row_number() OVER (ORDER BY id), id FROM ins
      """,
      [counts.users, tag]
    )

    q.(
      """
      INSERT INTO places (user_id, name, kind, geo, inserted_at, updated_at)
      SELECT bu.id, 'Place ' || g, 'volunteer', #{pt.("1 + (bu.i % 5)")}, now(), now()
      FROM generate_series(1, $1) g JOIN bu ON bu.i = 1 + (g % $2)
      """,
      [counts.places, counts.users]
    )

    words = sql_array(@shop_words)
    types = sql_array(@shop_types)
    cats = sql_array(@categories)

    q.(
      """
      WITH ins AS (
        INSERT INTO shops (user_id, name, slug, category, description, geo, opening_hours,
                           does_delivery, delivery_range_m, status, inserted_at, updated_at)
        SELECT bu.id,
               (#{words})[1 + g % #{length(@shop_words)}] || ' ' || (#{types})[1 + (g / 3) % #{length(@shop_types)}],
               'bench-' || lower($2) || '-' || g, (#{cats})[1 + g % #{length(@categories)}],
               'Neighbourhood shop number ' || g, #{pt.("1 + (bu.i % 5)")},
               CASE WHEN g % 3 = 0 THEN '{}'::jsonb
                    ELSE '{"mon":[["09:00","21:00"]],"tue":[["09:00","21:00"]],"wed":[["09:00","21:00"]],
                           "thu":[["09:00","21:00"]],"fri":[["09:00","21:00"]],"sat":[["09:00","22:00"]]}'::jsonb END,
               g % 2 = 0, 1000 + (g % 5) * 1000,
               CASE WHEN g % 40 = 0 THEN 'hidden' ELSE 'active' END, now(), now()
        FROM generate_series(1, $1) g JOIN bu ON bu.i = g
        RETURNING id, user_id
      )
      INSERT INTO bs SELECT row_number() OVER (ORDER BY id), id, user_id FROM ins
      """,
      [counts.shops, tag]
    )

    products = sql_array(@products)
    brands = sql_array(@brands)
    sizes = sql_array(@sizes)

    q.(
      """
      INSERT INTO catalog_items (shop_id, title, unit_label, price_paise, mrp_paise, in_stock,
                                 position, status, inserted_at, updated_at)
      SELECT bs.id,
             (#{brands})[1 + (g / 7) % #{length(@brands)}] || ' ' || (#{products})[1 + g % #{length(@products)}]
               || ' ' || (#{sizes})[1 + (g / 3) % #{length(@sizes)}],
             (#{sizes})[1 + (g / 3) % #{length(@sizes)}], 1000 + (g % 500) * 100, 1500 + (g % 500) * 100,
             g % 10 <> 0, g % 300, CASE WHEN g % 50 = 0 THEN 'hidden' ELSE 'active' END, now(), now()
      FROM generate_series(1, $1) g JOIN bs ON bs.i = 1 + (g % $2)
      """,
      [counts.items, counts.shops]
    )

    q.(
      """
      INSERT INTO posts (user_id, kind, title, body, geo, tags, business_category, priority,
                         likes_count, comments_count, status, inserted_at, updated_at)
      SELECT bu.id,
             (ARRAY['post','post','post','post','post','post','post','business','business','testimonial'])[1 + g % 10],
             (ARRAY['Need help','Lost dog','Water supply','Sale today','Fresh','Thank you','Road repair',
                    'Blood needed','Meeting','Festival'])[1 + g % 10] || ' ' || (#{products})[1 + g % #{length(@products)}],
             'Neighbourhood update number ' || g, #{pt.("1 + (bu.i % 5)")}, ARRAY['local'],
             CASE WHEN g % 10 IN (7, 8) THEN (#{cats})[1 + g % #{length(@categories)}] END,
             (ARRAY['low','low','low','medium','high'])[1 + g % 5], g % 60, g % 25,
             CASE WHEN g % 100 = 0 THEN 'hidden' ELSE 'active' END,
             now() - random() * interval '90 days', now()
      FROM generate_series(1, $1) g JOIN bu ON bu.i = 1 + (g % $2)
      """,
      [counts.posts, counts.users]
    )

    q.(
      """
      WITH ins AS (
        INSERT INTO sos_events (user_id, status, geo, escalation_level, inserted_at, updated_at)
        SELECT bu.id, CASE WHEN g % 10 = 0 THEN 'active' ELSE 'resolved' END, #{pt.("1 + (bu.i % 5)")},
               1, now() - random() * interval '60 days', now()
        FROM generate_series(1, $1) g JOIN bu ON bu.i = 1 + (g % $2)
        RETURNING id
      )
      INSERT INTO be SELECT row_number() OVER (ORDER BY id), id FROM ins
      """,
      [counts.sos_events, counts.users]
    )

    q.(
      """
      INSERT INTO sos_alerts (sos_event_id, recipient_id, kind, status, distance_m, inserted_at, updated_at)
      SELECT be.id, bu.id, 'volunteer', (ARRAY['sent','seen','accepted','declined','discarded'])[1 + g % 5],
             (g % 1000)::float8, now(), now()
      FROM generate_series(1, $1) g
      JOIN be ON be.i = 1 + (g / 50) % $3
      JOIN bu ON bu.i = 1 + ((g::bigint * 7919) % $2)
      ON CONFLICT DO NOTHING
      """,
      [counts.alerts, counts.users, counts.sos_events]
    )

    q.(
      """
      INSERT INTO orders (number, buyer_id, shop_id, seller_id, shop_name, status, fulfilment,
                          subtotal_paise, total_paise, inserted_at, updated_at)
      SELECT $3 || '-' || g, bu.id, bs.id, bs.user_id, 'Shop',
             (ARRAY['placed','accepted','preparing','delivered','picked_up','rejected'])[1 + g % 6],
             'pickup', 10000, 10000, now() - random() * interval '30 days', now()
      FROM generate_series(1, $1) g
      JOIN bs ON bs.i = 1 + (g % $2)
      JOIN bu ON bu.i = 1 + ((g::bigint * 31) % $4)
      """,
      [counts.orders, counts.shops, tag, counts.users]
    )

    q.(
      """
      INSERT INTO referrals (referrer_id, referred_id, inserted_at)
      SELECT a.id, b.id, now()
      FROM generate_series(1, $1) g
      JOIN bu a ON a.i = 1 + (g % GREATEST($2 / 20, 1))
      JOIN bu b ON b.i = $2 - g + 1
      WHERE a.id <> b.id
      ON CONFLICT DO NOTHING
      """,
      [counts.referrals, counts.users]
    )

    q.(
      """
      INSERT INTO activity_days (user_id, day)
      SELECT bu.id, current_date - (g / $2)::int
      FROM generate_series(0, $1 - 1) g JOIN bu ON bu.i = 1 + (g % $2)
      ON CONFLICT DO NOTHING
      """,
      [counts.activity_days, counts.users]
    )

    for t <- ~w(users places shops catalog_items posts sos_events sos_alerts orders referrals
                activity_days),
        do: q.("ANALYZE #{t}", [])

    :ok
  end

  # ------------------------------------------------------------------ running

  @db "sosbharat_bench"

  @doc """
  Points `SosBharat.Repo` at the `#{@db}` database (never dev or test) and starts only what the
  queries need (no endpoint, no Oban). Mix tasks only.
  """
  def start!(opts \\ []) do
    if Mix.env() == :prod, do: Mix.raise("the bench tasks do not run in prod")
    config = Application.get_env(:sos_bharat, SosBharat.Repo)

    config =
      config
      |> Keyword.drop([:url, :pool])
      |> Keyword.merge(database: @db, pool_size: 4, log: false, timeout: :infinity)

    Application.put_env(:sos_bharat, SosBharat.Repo, config)
    Application.put_env(:sos_bharat, :cache_enabled, [:search_synonyms])

    if opts[:create] do
      case SosBharat.Repo.__adapter__().storage_up(config) do
        :ok -> :ok
        {:error, :already_up} -> :ok
        {:error, e} -> Mix.raise("could not create #{@db}: #{inspect(e)}")
      end
    end

    {:ok, _} = Application.ensure_all_started(:ecto_sql)
    {:ok, _} = Application.ensure_all_started(:postgrex)
    {:ok, _} = SosBharat.Repo.start_link(config)
    {:ok, _} = SosBharat.Cache.start_link([])
    @db
  end

  @doc "Hot queries as `{name, fun}`; each fun takes a random city index (0..4)."
  # sobelow_skip ["SQL.Query"]
  def cases do
    import Ecto.Query

    alias SosBharat.{Admin, Commerce, Community, Neighbourhood, Rewards, Search}
    alias SosBharat.Accounts.User
    alias SosBharat.Safety.Sos

    viewer = Repo.one!(from u in User, where: u.status == "active", order_by: u.id, limit: 1)

    [[seller_id]] =
      Repo.query!("SELECT seller_id FROM orders GROUP BY 1 ORDER BY count(*) DESC LIMIT 1").rows

    seller = Repo.get!(User, seller_id)

    [[busy_id]] =
      Repo.query!("SELECT recipient_id FROM sos_alerts GROUP BY 1 ORDER BY count(*) DESC LIMIT 1").rows

    busy = Repo.get!(User, busy_id)
    [[event_id]] = Repo.query!("SELECT max(id) FROM sos_events").rows

    terms =
      ~w(atta aata rice doodh masala shoes soap आटा biscuits paneer kirana medicos chawal) ++
        ["5 kg aata chahiye", "amul doodh", "medical near me", "ashirvad atta", "garm masla"]

    prefixes = ~w(at ri mas sho bis pan ama tat gh)

    near = fn c ->
      {_, _, lat, lng} = Enum.at(@cities, c)
      {lat + (:rand.uniform() - 0.5) * 0.1, lng + (:rand.uniform() - 0.5) * 0.1}
    end

    ok = fn
      {:ok, _} -> :ok
      {:ok, _, _} -> :ok
      {:ok, _, _, _} -> :ok
      %{} -> :ok
      other -> raise "unexpected #{inspect(other)}"
    end

    [
      {"feed (1000 km, ranked)",
       fn c ->
         {lat, lng} = near.(c)
         ok.(Community.feed(viewer, %{"lat" => lat, "lng" => lng}))
       end},
      {"feed search q=water",
       fn c ->
         {lat, lng} = near.(c)
         ok.(Community.feed(viewer, %{"lat" => lat, "lng" => lng, "q" => "water"}))
       end},
      {"shops nearby (20 km)",
       fn c ->
         {lat, lng} = near.(c)
         ok.(Commerce.nearby(%{"lat" => lat, "lng" => lng}))
       end},
      {"search nearby (5 km)",
       fn c ->
         {lat, lng} = near.(c)
         ok.(Search.nearby(%{"lat" => lat, "lng" => lng, "q" => Enum.random(terms)}))
       end},
      {"search nearby (25 km)",
       fn c ->
         {lat, lng} = near.(c)

         ok.(
           Search.nearby(%{
             "lat" => lat,
             "lng" => lng,
             "q" => Enum.random(terms),
             "radius_m" => "25000"
           })
         )
       end},
      {"search suggest",
       fn c ->
         {lat, lng} = near.(c)
         ok.(Search.suggest(%{"lat" => lat, "lng" => lng, "q" => Enum.random(prefixes)}))
       end},
      {"SOS volunteer lookup (1 km)",
       fn c ->
         {lat, lng} = near.(c)
         Repo.query!(Sos.volunteer_sql(), [lng, lat, 1000.0, viewer.id, event_id, 50])
       end},
      {"SOS volunteer lookup (3 km)",
       fn c ->
         {lat, lng} = near.(c)
         Repo.query!(Sos.volunteer_sql(), [lng, lat, 3000.0, viewer.id, event_id, 50])
       end},
      {"alerts list", fn _ -> ok.(Sos.list_alerts(busy, %{"status" => "all"})) end},
      {"orders inbox (shop)", fn _ -> ok.(Commerce.list_orders(seller, %{"role" => "shop"})) end},
      {"orders (buyer)", fn _ -> ok.(Commerce.list_orders(viewer, %{})) end},
      {"leaderboard city",
       fn c ->
         {city, _, _, _} = Enum.at(@cities, c)
         {sql, params} = Rewards.leaderboard_query(viewer.id, {"city", city, nil, nil, nil})
         Repo.query!(sql, params)
       end},
      {"leaderboard nearby (5 km)",
       fn c ->
         {lat, lng} = near.(c)
         {sql, params} = Rewards.leaderboard_query(viewer.id, {"nearby", nil, lng, lat, 5000.0})
         Repo.query!(sql, params)
       end},
      {"leaderboard country (SQL; shared 5-min cache)",
       fn _ ->
         {sql, params} = Rewards.leaderboard_query(viewer.id, {"country", nil, nil, nil, nil})
         Repo.query!(sql, params)
       end},
      {"neighbourhood stats",
       fn c ->
         {lat, lng} = near.(c)
         Neighbourhood.summary(SosBharat.Geo.Cell.of(lat, lng))
       end},
      {"admin users q=name", fn _ -> ok.(Admin.list_users(%{"q" => "kavita iyer"})) end},
      {"admin users q=phone", fn _ -> ok.(Admin.list_users(%{"q" => "0012345"})) end},
      {"admin SOS list (active)", fn _ -> ok.(Admin.list_sos(%{"status" => "active"})) end}
    ]
  end

  @doc "Runs each case `n` times (after a warm-up) and returns `[{name, p50_ms, p95_ms}]`."
  def run(n \\ 200) do
    :rand.seed(:exsss, {1, 2, 3})

    for {name, fun} <- cases() do
      for _ <- 1..10, do: fun.(:rand.uniform(5) - 1)

      times =
        for _ <- 1..n do
          c = :rand.uniform(5) - 1
          {us, _} = :timer.tc(fn -> fun.(c) end)
          us / 1000
        end
        |> Enum.sort()

      {name, pct(times, 0.5), pct(times, 0.95)}
    end
  end

  defp pct(sorted, p), do: Enum.at(sorted, min(length(sorted) - 1, floor(length(sorted) * p)))

  defp sql_array(list),
    do:
      "ARRAY[" <> Enum.map_join(list, ",", &("'" <> String.replace(&1, "'", "''") <> "'")) <> "]"
end
