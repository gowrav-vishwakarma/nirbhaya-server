defmodule SosBharat.Search do
  @moduledoc """
  Nearby search over catalog items, shops and community posts (docs/api.md §7).

  `Search.Query` turns the typed text into words, each with its synonyms. Every word is matched
  on its own: full text, or trigram similarity on the title/name for misspelt titles. Results
  that match the most words win, so one odd word never empties the page. One SQL statement ranks
  all three types:

      score = (text rank + similarity to what was typed) × distance_factor × availability

  Geo first, then text: shops within the radius come from the partial GiST index on active
  shops; items are searched only in those shops (`shop_id = ANY(...)`, btree + GIN). When the
  app names no radius and 5 km has no full match, 25 km is searched. The cursor is keyset on
  (score, distance, type, id) and carries the radius. Rows are loaded with one query per type.
  """
  import Ecto.Query

  alias SosBharat.{Clock, Commerce, Pagination, Repo}
  alias SosBharat.Commerce.{CatalogItem, Shop}
  alias SosBharat.Community.Post
  alias SosBharat.Search.{Query, Synonyms}

  @types ~w(item shop post)
  @post_kinds ~w(business offer job help classified post request event)
  @near_m 5_000
  @far_m 25_000
  @rank_type %{1 => "item", 2 => "shop", 3 => "post"}

  # Step 1: active shops within the radius (partial GiST), with distance and open-now.
  @shops_sql """
  SELECT s.id, ST_Distance(s.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography) AS d,
         (NOT s.is_paused AND s.accepting_orders AND sb_hours_open(s.opening_hours, $5)) AS open_now,
         s.does_delivery, s.delivery_range_m
  FROM shops s
  WHERE s.status = 'active'
    AND ST_DWithin(s.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, $3)
    AND ($4::text IS NULL OR s.category = $4::text)
  """

  # Step 2: items of those shops ($22 is the id array, so the planner knows its size), the
  # shops themselves, and posts; ranked and cut with the keyset cursor. $4/$5 hold one entry per
  # word: its tsquery and its text for trigram matching (or NULL). `best` keeps the results that
  # match as many words as the best one does.
  @search_sql """
  WITH nsf AS MATERIALIZED (
    SELECT * FROM unnest($22::bigint[], $23::float8[], $24::boolean[]) AS u(id, d, open_now)
  ),
  tok AS MATERIALIZED (
    SELECT to_tsquery('simple', t.q) AS q, t.w, t.k
    FROM unnest($4::text[], $5::text[]) WITH ORDINALITY AS t(q, w, k)
  ),
  -- `shop_id = ANY(array)` lets the planner AND the btree on shop_id with one GIN index per
  -- branch (full text, trigram); an OR of both in one scan would not.
  item_tok AS (
    SELECT i.id, tok.k, ts_rank(i.search, tok.q) AS r
    FROM tok JOIN catalog_items i ON i.search @@ tok.q
    WHERE $13::boolean AND i.status = 'active' AND i.shop_id = ANY($22::bigint[])
      AND (NOT $16::boolean OR i.in_stock)
    UNION ALL
    SELECT i.id, tok.k, 0.5 * word_similarity(tok.w, i.title_norm)
    FROM tok JOIN catalog_items i ON tok.w <% i.title_norm
    WHERE $13::boolean AND i.status = 'active' AND i.shop_id = ANY($22::bigint[])
      AND (NOT $16::boolean OR i.in_stock)
  ),
  item_hits AS MATERIALIZED (
    SELECT id, count(DISTINCT k) AS m, sum(r) AS tr FROM item_tok GROUP BY id
  ),
  shop_hits AS (
    SELECT s.id, s.name_norm, count(*) AS m,
      sum(ts_rank(s.search, tok.q) + coalesce(0.5 * word_similarity(tok.w, s.name_norm), 0)) AS tr
    FROM shops s JOIN tok ON s.search @@ tok.q OR tok.w <% s.name_norm
    WHERE $14::boolean AND s.id = ANY($22::bigint[])
    GROUP BY s.id
  ),
  post_hits AS (
    SELECT p.id, count(*) AS m, sum(ts_rank(p.search, tok.q)) AS tr
    FROM tok JOIN posts p ON p.search @@ tok.q
    WHERE $15::boolean AND NOT $7::boolean AND NOT $8::boolean AND NOT $16::boolean
      AND p.status = 'active' AND p.kind IN ('business', 'offer', 'job', 'help', 'classified', 'post', 'request', 'event')
      AND p.kind = ANY($21::text[]) AND p.show_location
      AND (p.expires_at IS NULL OR p.expires_at > $9)
      AND ST_DWithin(p.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, $3)
      AND ($6::text IS NULL OR p.business_category = $6::text)
    GROUP BY p.id
  ),
  hits AS (
    SELECT 1 AS t, i.id, i.shop_id AS shop_id, nsf.d, nsf.open_now, ih.m,
      (ih.tr + word_similarity($19, i.title_norm)
        + CASE WHEN i.search @@ to_tsquery('simple', $20) THEN 0.3 ELSE 0 END)
        * sb_distance_factor(nsf.d)
        * CASE WHEN NOT i.in_stock THEN 0.5 WHEN nsf.open_now THEN 1.2 ELSE 1.0 END AS raw
    FROM item_hits ih JOIN catalog_items i ON i.id = ih.id JOIN nsf ON nsf.id = i.shop_id
    UNION ALL
    SELECT 2, sh.id, sh.id, nsf.d, nsf.open_now, sh.m,
      (sh.tr + word_similarity($19, sh.name_norm))
        * sb_distance_factor(nsf.d)
        * CASE WHEN nsf.open_now THEN 1.2 ELSE 1.0 END
    FROM shop_hits sh JOIN nsf ON nsf.id = sh.id
    UNION ALL
    SELECT 3, p.id, p.shop_id, g.d, NULL, ph.m,
      (ph.tr + word_similarity($19, sb_norm(coalesce(p.title, '')))) * sb_distance_factor(g.d)
        -- Someone offering it comes before people talking about it.
        * CASE WHEN p.kind IN ('post', 'request', 'event') THEN 0.5 ELSE 1.0 END
    FROM post_hits ph JOIN posts p ON p.id = ph.id,
      LATERAL (SELECT ST_Distance(p.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography) AS d) g
  ),
  best AS (SELECT max(m) AS m FROM hits),
  ranked AS (
    SELECT t, id, shop_id, open_now, hits.m, round(raw::numeric, 6)::float8 AS score,
           round(d::numeric, 1)::float8 AS d
    FROM hits JOIN best ON best.m = hits.m
  )
  SELECT t, id, shop_id, score, d, open_now, m FROM ranked
  WHERE $10::float8 IS NULL OR score < $10::float8
     OR (score = $10::float8 AND (d, t, id) > ($11::float8, $12::int, $17::bigint))
  ORDER BY score DESC, d ASC, t ASC, id ASC
  LIMIT $18
  """

  @doc false
  def search_sql, do: @search_sql

  @doc """
  `GET /search/nearby`. Returns `{:ok, results, next_cursor, matched}`; each result is
  `%{type, distance_m, score}` plus `item`/`shop`/`card` or `post`. `matched` is `"all"` when the
  results have every word of the search, else `"some"`. Pass the `viewer` when known: minors
  don't see jobs.
  """
  def nearby(params, viewer \\ nil) do
    with {:ok, args, limit, now, point} <- nearby_args(params, viewer) do
      wanted = length(Enum.at(args, 3))
      full? = fn rows -> match?([[_, _, _, _, _, _, m] | _] when m >= wanted, rows) end
      rows = run(args, params)

      {rows, radius} =
        if not full?.(rows) and widen?(params),
          do: {run(List.replace_at(args, 2, @far_m * 1.0), params), @far_m},
          else: {rows, round(Enum.at(args, 2))}

      {:ok, rows_page, next} =
        Pagination.page(rows, limit, fn [t, id, _shop, score, d, _open, _m] ->
          [score, d, t, id, radius]
        end)

      {:ok, hydrate(rows_page, point, now), next, if(full?.(rows), do: "all", else: "some")}
    end
  end

  defp run(args, params), do: Repo.query!(@search_sql, args ++ shop_arrays(args, params)).rows

  # Only the first page may look further away; later pages keep the radius in the cursor.
  defp widen?(params), do: params["radius_m"] in [nil, ""] and params["cursor"] in [nil, ""]

  @doc false
  def shops_sql, do: @shops_sql

  @doc "Step 1: `[ids, distances, open_now]` of the shops that pass the shop filters."
  def shop_arrays(
        [lng, lat, radius, _words, _fuzzy, category, open?, delivers?, now | rest],
        _params
      ) do
    [items?, shops? | _] = Enum.drop(rest, 3)

    rows =
      if items? or shops?,
        do: Repo.query!(@shops_sql, [lng, lat, radius, category, now]).rows,
        else: []

    rows =
      Enum.filter(rows, fn [_id, d, open_now, does_delivery, range] ->
        (not open? or open_now) and (not delivers? or (does_delivery and d <= range))
      end)

    [
      Enum.map(rows, &Enum.at(&1, 0)),
      Enum.map(rows, &Enum.at(&1, 1)),
      Enum.map(rows, &Enum.at(&1, 2))
    ]
  end

  @doc false
  def nearby_args(params, viewer \\ nil) do
    with {:ok, point} <- point(params),
         {:ok, qn} <- query(params["q"], 2),
         {:ok, types} <- types(params["types"]),
         {:ok, cursor} <- Pagination.decode(params["cursor"]),
         {:ok, {cs, cd, ct, cid, page_radius}} <- cursor(cursor) do
      %Geo.Point{coordinates: {lng, lat}} = point
      limit = min(Pagination.limit(params), 30)
      radius = page_radius || clamp(int(params["radius_m"], @near_m), 100, @far_m)
      now = Clock.now()
      query = Query.parse(qn)

      args = [
        lng,
        lat,
        radius * 1.0,
        Enum.map(query.words, &elem(&1, 0)),
        Enum.map(query.words, &elem(&1, 1)),
        blank(params["category"]),
        truthy?(params["open_now"]),
        truthy?(params["delivers_to_me"]),
        now,
        cs,
        cd,
        ct,
        "item" in types,
        "shop" in types,
        "post" in types,
        truthy?(params["in_stock"]),
        cid,
        limit + 1,
        query.text,
        query.extra || "",
        SosBharat.Community.kinds_for(@post_kinds, viewer)
      ]

      {:ok, args, limit, now, point}
    end
  end

  @suggest_sql """
  WITH ns AS MATERIALIZED (
    SELECT s.id, s.name, s.name_norm, s.search FROM shops s
    WHERE s.status = 'active'
      AND ST_DWithin(s.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, 10000)
  ),
  hits AS (
    SELECT * FROM (
      SELECT DISTINCT ON (c.title_norm) c.title AS text, 'item' AS type,
             starts_with(c.title_norm, $3) AS starts, word_similarity($3, c.title_norm) AS sim
      FROM (
        SELECT i.title, i.title_norm FROM catalog_items i
        WHERE i.shop_id = ANY(ARRAY(SELECT id FROM ns)) AND i.status = 'active'
          AND (i.title_norm LIKE $4 OR i.title_norm LIKE $5)
        UNION ALL
        -- Its own branch, so the full text index is used.
        SELECT i.title, i.title_norm FROM catalog_items i
        WHERE i.shop_id = ANY(ARRAY(SELECT id FROM ns)) AND i.status = 'active'
          AND i.search @@ to_tsquery('simple', $6)
      ) c
      ORDER BY c.title_norm
    ) x
    UNION ALL
    SELECT * FROM (
      SELECT DISTINCT ON (ns.name_norm) ns.name, 'shop', starts_with(ns.name_norm, $3),
             word_similarity($3, ns.name_norm)
      FROM ns WHERE ns.name_norm LIKE $4 OR ns.name_norm LIKE $5
         OR ns.search @@ to_tsquery('simple', $6)
      ORDER BY ns.name_norm
    ) y
  )
  SELECT text, type FROM hits ORDER BY starts DESC, sim DESC, length(text), text LIMIT 8
  """

  @doc false
  def suggest_sql, do: @suggest_sql

  @doc """
  `GET /search/suggest`: up to 8 item/shop names within 10 km for what is typed so far: a word that starts so,
  or what the word means ("doo" -> doodh -> milk).
  """
  def suggest(params) do
    with {:ok, %Geo.Point{coordinates: {lng, lat}}} <- point(params),
         {:ok, qn} <- query(params["q"], 1) do
      %{rows: rows} = Repo.query!(@suggest_sql, suggest_args(lng, lat, qn))
      {:ok, Enum.map(rows, fn [text, type] -> %{text: text, type: type} end)}
    end
  end

  @doc false
  def suggest_args(lng, lat, qn),
    do: [lng, lat, qn, qn <> "%", "% " <> qn <> "%", suggest_tsquery(qn)]

  # One letter means nothing yet.
  defp suggest_tsquery(qn) do
    if String.length(qn) < 2, do: "", else: qn |> Query.parse(prefix: true) |> Query.all()
  end

  # ------------------------------------------------------------------ hydrate

  defp hydrate(rows, _point, now) do
    by_type = Enum.group_by(rows, &Enum.at(&1, 0), &Enum.at(&1, 1))

    shop_ids =
      rows |> Enum.filter(&(hd(&1) in [1, 2])) |> Enum.map(&Enum.at(&1, 2)) |> Enum.uniq()

    items = load(CatalogItem, by_type[1])
    shops = load(Shop, shop_ids)
    posts = load(from(p in Post, preload: [:user]), by_type[3])

    ctx = %{items: items, shops: shops, posts: posts, now: now}

    Enum.flat_map(rows, fn [t, id, shop_id, score, d, open_now, _m] ->
      row = %{id: id, shop_id: shop_id, d: d, open_now: open_now}
      base = %{type: @rank_type[t], score: score, distance_m: round(d)}
      result(@rank_type[t], base, row, ctx)
    end)
  end

  defp result("item", base, row, ctx) do
    with %CatalogItem{} = item <- ctx.items[row.id],
         %Shop{} = shop <- ctx.shops[row.shop_id] do
      card = %{Commerce.shop_card_data(shop, row.d, ctx.now) | is_open_now: row.open_now}
      [Map.merge(base, %{item: item, card: card})]
    else
      _ -> []
    end
  end

  defp result("shop", base, row, ctx) do
    case ctx.shops[row.id] do
      %Shop{} = shop ->
        card = %{Commerce.shop_card_data(shop, row.d, ctx.now) | is_open_now: row.open_now}
        [Map.put(base, :card, card)]

      _ ->
        []
    end
  end

  defp result("post", base, row, ctx) do
    case ctx.posts[row.id] do
      %Post{} = post -> [Map.merge(base, %{post: post, distance_km: row.d / 1000})]
      _ -> []
    end
  end

  defp load(_q, nil), do: %{}
  defp load(_q, []), do: %{}
  defp load(q, ids), do: Repo.all(from x in q, where: x.id in ^ids) |> Map.new(&{&1.id, &1})

  # ------------------------------------------------------------------ params

  @doc "One tsquery for a normalised query: every word needed, synonyms included."
  defdelegate tsquery(qn), to: Query

  defp point(params) do
    case SosBharat.Geo.parse(params) do
      {:ok, p} -> {:ok, p}
      _ -> {:error, {:validation, %{lat: ["lat and lng are required"]}}}
    end
  end

  defp query(q, min) when is_binary(q) do
    qn = Synonyms.normalize(q)

    cond do
      String.length(q) > 80 ->
        {:error, {:validation, %{q: ["must be at most 80 characters"]}}}

      String.length(qn) < min ->
        {:error, {:validation, %{q: ["must have at least #{min} letters or digits"]}}}

      true ->
        {:ok, qn}
    end
  end

  defp query(_, _), do: {:error, {:validation, %{q: ["is required"]}}}

  defp types(nil), do: {:ok, @types}
  defp types(""), do: {:ok, @types}

  defp types(s) when is_binary(s) do
    list = s |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

    if list != [] and Enum.all?(list, &(&1 in @types)),
      do: {:ok, list},
      else: types(:bad)
  end

  defp types(_),
    do: {:error, {:validation, %{types: ["must be a comma list of item, shop, post"]}}}

  defp cursor(nil), do: {:ok, {nil, nil, nil, nil, nil}}

  defp cursor([s, d, t, id, radius])
       when is_number(s) and is_number(d) and t in 1..3 and is_integer(id) and
              radius in 100..@far_m,
       do: {:ok, {s * 1.0, d * 1.0, t, id, radius}}

  defp cursor(_), do: {:error, :bad_cursor}

  defp truthy?(v), do: v in [true, "true", "1"]

  defp blank(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      t -> t
    end
  end

  defp blank(_), do: nil

  defp int(nil, default), do: default

  defp int(s, default) do
    case Integer.parse(to_string(s)) do
      {n, ""} -> n
      _ -> default
    end
  end

  defp clamp(n, lo, hi), do: n |> max(lo) |> min(hi)
end
