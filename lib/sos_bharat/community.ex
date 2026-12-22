defmodule SosBharat.Community do
  @moduledoc """
  Posts, the ranked nearby feed (legacy §4.7 scoring, in SQL), search, likes, comments,
  shares, reports, daily limits (Asia/Kolkata days). Shops and orders: `SosBharat.Commerce`.
  Counters are updated in the same transaction as the row they count.
  """
  import Ecto.Query

  alias SosBharat.{
    AuditLog,
    Clock,
    Media,
    Notifications,
    Pagination,
    RateLimit,
    Repo,
    Rewards
  }

  alias SosBharat.Accounts.User
  alias SosBharat.Community.{Comment, Kinds, ModerationLists, Post, PostReport}
  alias SosBharat.Geo.Cell
  alias SosBharat.Safety.Place

  # ------------------------------------------------------------------ feed

  @feed_wide 600
  @feed_local 400
  @feed_local_m 15_000.0

  # Candidates (bounded, so scoring never touches the whole table):
  # * wide: the newest 600 posts of the last 30 days within the radius, walking
  #   posts_active_recent_index newest first and checking the distance per row (in a city most
  #   rows pass, so this stops early; a GiST scan over a 1000 km box would read every post);
  # * local: the newest 400 posts within 15 km, any age, so
  #   nearby posts are never crowded out by a busy metro.
  # The v2 §4.7 score is computed on that union only.
  # Shuffle: each score is nudged by up to ±$15 (setting `feed.shuffle`) with a per-post hash of
  # the refresh's seed $14, so every refresh is a little different while paging stays stable (the
  # seed travels in the cursor). Off for searches, where relevance decides.
  @local_all """
  (SELECT p.id FROM posts p
     WHERE $1::float8 IS NOT NULL AND p.status = 'active' AND p.inserted_at <= $3::timestamptz
       AND ($5::text IS NULL OR p.business_category = $5::text OR p.details->>'category' = $5::text)
       AND p.kind = ANY($10::text[])
       AND (p.expires_at IS NULL OR p.expires_at > $3::timestamptz)
       AND ST_DWithin(p.geo, ST_SetSRID(ST_MakePoint($1::float8, $2::float8), 4326)::geography,
                      LEAST($12::float8, $6::float8))
       AND ($4::text IS NULL OR p.search @@ to_tsquery('simple', $4::text))
     ORDER BY p.inserted_at DESC, p.id DESC
     LIMIT $13)
  """
  # The plain feed (no words, no category): the newest 40 of every ~5 km area around, then the
  # newest 400 of those. Reads about 2,000 rows where the query above reads every post in the city,
  # and one busy area can't take all the places. When that finds fewer than 400 (a small town is
  # often a single area), up to 400 per area are read instead, so nothing nearby is left out.
  # $16 = the areas (posts_active_area_index).
  @newest_per_area """
  SELECT c.id FROM unnest($16::text[]) AS area
     CROSS JOIN LATERAL (
       SELECT p.id, p.inserted_at, p.geo FROM posts p
       WHERE p.status = 'active' AND left(p.cell, 5) = area AND p.inserted_at <= $3::timestamptz
         AND p.kind = ANY($10::text[]) AND (p.expires_at IS NULL OR p.expires_at > $3::timestamptz)
       ORDER BY p.inserted_at DESC, p.id DESC
       LIMIT PER_AREA) c
     WHERE ST_Distance(c.geo, ST_SetSRID(ST_MakePoint($1::float8, $2::float8), 4326)::geography, false)
           <= LEAST($12::float8, $6::float8)
     ORDER BY c.inserted_at DESC, c.id DESC
     LIMIT $13
  """
  @local_areas """
  (WITH few AS MATERIALIZED (#{String.replace(@newest_per_area, "PER_AREA", "40")})
   SELECT id FROM few
   UNION
   SELECT id FROM (#{String.replace(@newest_per_area, "PER_AREA", "$13")}) AS deeper
   WHERE (SELECT count(*) FROM few) < $13)
  """

  @feed_template """
  WITH params AS (
    SELECT CASE WHEN $1::float8 IS NULL THEN NULL
                ELSE ST_SetSRID(ST_MakePoint($1::float8, $2::float8), 4326)::geography END AS here,
           CASE WHEN $4::text IS NULL THEN NULL ELSE to_tsquery('simple', $4::text) END AS q
  ),
  cand AS (
    (SELECT p.id FROM posts p
     WHERE p.status = 'active' AND p.inserted_at <= $3::timestamptz
       AND p.inserted_at > $3::timestamptz - interval '30 days'
       AND ($5::text IS NULL OR p.business_category = $5::text OR p.details->>'category' = $5::text)
       AND p.kind = ANY($10::text[])
       AND (p.expires_at IS NULL OR p.expires_at > $3::timestamptz)
       AND ($1::float8 IS NULL OR (p.geo IS NOT NULL AND ST_Distance(p.geo,
             ST_SetSRID(ST_MakePoint($1::float8, $2::float8), 4326)::geography, false) <= $6::float8))
       AND ($4::text IS NULL OR p.search @@ to_tsquery('simple', $4::text))
     ORDER BY p.inserted_at DESC, p.id DESC
     LIMIT $11)
    UNION
    LOCAL_POSTS
  ),
  base AS (
    SELECT p.id, p.likes_count, p.comments_count, p.priority,
      EXTRACT(EPOCH FROM ($3::timestamptz - p.inserted_at)) / 3600.0 AS age_h,
      CASE WHEN params.here IS NULL OR p.geo IS NULL THEN NULL
           ELSE ST_Distance(p.geo, params.here) / 1000.0 END AS dist_km,
      CASE WHEN params.q IS NULL THEN 0 ELSE ts_rank(p.search, params.q) END AS rel,
      params.here IS NOT NULL AS has_geo, params.q IS NOT NULL AS has_q
    FROM cand c JOIN posts p ON p.id = c.id, params
  ),
  scored AS (
    SELECT id, dist_km, round(((
      CASE WHEN has_q THEN 2 * rel ELSE 0 END +
      CASE WHEN has_q THEN 0.5 ELSE 1 END * (
        (0.6 * (CASE WHEN age_h < 6 THEN 1.5 WHEN age_h < 24 THEN 1.3 WHEN age_h < 72 THEN 1.1
                     WHEN age_h < 168 THEN 1.0 ELSE GREATEST(0.4, exp(-(age_h / 24.0) / 14.0)) END)
         + CASE WHEN has_geo THEN 0.2 * (CASE WHEN dist_km <= 1 THEN 1.5 WHEN dist_km <= 5 THEN 1.3
                     WHEN dist_km <= 10 THEN 1.1 ELSE GREATEST(0.5, 1 - dist_km / 1000.0) END) ELSE 0 END)
        * (CASE WHEN likes_count + 2 * comments_count > 100 THEN 1.3
                WHEN likes_count + 2 * comments_count > 50 THEN 1.2
                WHEN likes_count + 2 * comments_count > 20 THEN 1.1 ELSE 1.0 END)
        * (CASE priority WHEN 'high' THEN 1.6 WHEN 'medium' THEN 1.3 ELSE 1.0 END)
      )
    ) * (1 + $15::float8 * (2 * (('x' || substr(md5(id::text || ':' || $14::bigint::text), 1, 8))::bit(32)::bigint
                                 / 4294967295.0) - 1))
    )::numeric, 6)::float8 AS score
    FROM base
  )
  SELECT id, score, dist_km FROM scored
  WHERE $7::float8 IS NULL OR score < $7::float8 OR (score = $7::float8 AND id < $8::bigint)
  ORDER BY score DESC, id DESC
  LIMIT $9
  """

  @feed_radius_m 1_000_000.0

  @feed_sql String.replace(@feed_template, "LOCAL_POSTS", @local_areas)
  @feed_filtered_sql String.replace(@feed_template, "LOCAL_POSTS", @local_all)

  @doc false
  def feed_sql, do: @feed_sql
  @doc false
  def feed_filtered_sql, do: @feed_filtered_sql

  @minor_age_groups ~w(under_13 girl_13_18 boy_13_18)

  @doc "Ranked feed. Returns `{:ok, [%{post, score, distance_km, liked}], next_cursor}`."
  def feed(%User{} = viewer, params) do
    limit = Pagination.limit(params, 10)

    with :ok <- SosBharat.Policy.authorize(:use_community, viewer),
         {:ok, geo} <- optional_geo(params),
         {:ok, q} <- search_query(params["q"]),
         {:ok, kinds} <- feed_kinds(params["kinds"]),
         kinds = without_jobs_for_minors(kinds, viewer),
         {:ok, cursor} <- Pagination.decode(params["cursor"]),
         {:ok, {ref_time, cs, cid, seed}} <- feed_cursor(cursor) do
      shuffle = if q, do: 0.0, else: shuffle_strength()

      {lng, lat} = if geo, do: geo.coordinates, else: {nil, nil}
      category = blank_to_nil(params["category"])

      args = [
        lng,
        lat,
        ref_time,
        q,
        category,
        @feed_radius_m,
        cs,
        cid,
        limit + 1,
        kinds,
        @feed_wide,
        @feed_local_m,
        @feed_local,
        seed,
        shuffle
      ]

      %{rows: rows} =
        if q || category,
          do: Repo.query!(@feed_filtered_sql, args),
          else: Repo.query!(@feed_sql, args ++ [areas_around(lat, lng)])

      {:ok, rows, next} =
        Pagination.page(rows, limit, fn [id, score, _] ->
          [DateTime.to_iso8601(ref_time), score, id, seed]
        end)

      {:ok, hydrate(rows, viewer), next}
    end
  end

  # The ~5 km areas (geohash, 5 letters) that touch the local radius.
  defp areas_around(nil, _lng), do: []
  defp areas_around(lat, lng), do: Cell.within(lat, lng, @feed_local_m, 5)

  defp shuffle_strength do
    case SosBharat.Settings.get("feed.shuffle") do
      n when is_number(n) and n >= 0 and n <= 0.5 -> n * 1.0
      _ -> Application.get_env(:sos_bharat, :feed_shuffle, 0.12) * 1.0
    end
  end

  defp hydrate(rows, viewer) do
    ids = Enum.map(rows, &hd/1)

    posts =
      from(p in Post, where: p.id in ^ids, preload: [:user])
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    liked = liked_ids(viewer, ids)
    going = going_ids(viewer, for({_, %Post{kind: "event"}} = {id, _} <- posts, do: id))
    top = top_comments(for({id, %Post{comments_count: n}} <- posts, n > 0, do: id))

    Enum.flat_map(rows, fn [id, score, dist] ->
      case posts[id] do
        nil ->
          []

        post ->
          [
            %{
              post: post,
              score: score,
              distance_km: dist,
              liked: MapSet.member?(liked, id),
              going: MapSet.member?(going, id),
              top_comment: top[id]
            }
          ]
      end
    end)
  end

  defp going_ids(nil, _), do: MapSet.new()
  defp going_ids(_, []), do: MapSet.new()

  defp going_ids(%User{id: uid}, ids) do
    from(r in "post_reactions",
      where: r.user_id == ^uid and r.kind == "rsvp" and r.post_id in ^ids,
      select: r.post_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "The comment shown under the post in the feed, or nil."
  def top_comment(%Post{comments_count: 0}), do: nil
  def top_comment(%Post{id: id}), do: top_comments([id])[id]

  # The feed card's comment preview: per post, the most liked top-level comment (newest on a
  # tie). One DISTINCT ON query for the page, only for posts that have comments.
  defp top_comments([]), do: %{}

  defp top_comments(ids) do
    from(c in Comment,
      where: c.post_id in ^ids and c.status == "active" and is_nil(c.parent_id),
      distinct: c.post_id,
      order_by: [asc: c.post_id, desc: c.likes_count, desc: c.id],
      preload: [:user]
    )
    |> Repo.all()
    |> Map.new(&{&1.post_id, &1})
  end

  def going?(nil, _post), do: false
  def going?(_, %Post{kind: kind}) when kind != "event", do: false

  def going?(%User{id: uid}, %Post{id: pid}),
    do:
      Repo.exists?(
        from r in "post_reactions",
          where: r.user_id == ^uid and r.post_id == ^pid and r.kind == "rsvp"
      )

  @doc """
  "I'm going" on an event (`post_reactions` kind rsvp). Keeps `details.rsvp_count` in step and
  refuses once `details.capacity` is reached. Returns the new count.
  """
  def rsvp(%Post{kind: "event"} = post, %User{} = user) do
    with :ok <- SosBharat.Policy.authorize(:contribute, user),
         :ok <- RateLimit.check(:likes, user.id),
         :ok <- event_open(post) do
      Repo.transaction(fn ->
        count = rsvp_count(post.id, lock: true)
        cap = (post.details || %{})["capacity"]

        if is_integer(cap) and count >= cap and not going?(user, post),
          do: Repo.rollback({:conflict, "event_full", "This event is full."})

        {n, _} =
          Repo.insert_all(
            "post_reactions",
            [%{post_id: post.id, user_id: user.id, kind: "rsvp", inserted_at: Clock.now()}],
            on_conflict: :nothing
          )

        if n == 1, do: bump_rsvp(post.id, 1), else: count
      end)
    end
  end

  def rsvp(_post, _user), do: {:error, {:validation, %{kind: ["must be event"]}}}

  def unrsvp(%Post{kind: "event"} = post, %User{} = user) do
    Repo.transaction(fn ->
      {n, _} =
        from(r in "post_reactions",
          where: r.post_id == ^post.id and r.user_id == ^user.id and r.kind == "rsvp"
        )
        |> Repo.delete_all()

      if n == 1, do: bump_rsvp(post.id, -1), else: rsvp_count(post.id)
    end)
  end

  def unrsvp(_post, _user), do: {:error, {:validation, %{kind: ["must be event"]}}}

  defp event_open(%Post{status: "active", expires_at: at}) do
    if is_nil(at) or DateTime.compare(at, Clock.now()) == :gt,
      do: :ok,
      else: {:error, {:unprocessable, "event_over", "This event is over."}}
  end

  defp event_open(_), do: {:error, {:unprocessable, "event_over", "This event is over."}}

  defp rsvp_count(pid, opts \\ []) do
    q =
      from p in Post,
        where: p.id == ^pid,
        select: fragment("COALESCE((?->>'rsvp_count')::int, 0)", p.details)

    q = if opts[:lock], do: lock(q, "FOR UPDATE"), else: q
    Repo.one(q)
  end

  defp bump_rsvp(pid, by) do
    {1, [n]} =
      from(p in Post,
        where: p.id == ^pid,
        update: [
          set: [
            details:
              fragment(
                "jsonb_set(COALESCE(?, '{}'::jsonb), '{rsvp_count}', to_jsonb(GREATEST(COALESCE((?->>'rsvp_count')::int, 0) + ?, 0)))",
                p.details,
                p.details,
                ^by
              )
          ]
        ],
        select: fragment("(?->>'rsvp_count')::int", p.details)
      )
      |> Repo.update_all([])

    n
  end

  defp liked_ids(nil, _), do: MapSet.new()

  defp liked_ids(%User{id: uid}, ids) do
    from(l in "post_likes", where: l.user_id == ^uid and l.post_id in ^ids, select: l.post_id)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "Which of these comments `user` likes."
  def liked_comment_ids(%User{id: uid}, ids) do
    from(l in "comment_likes",
      where: l.user_id == ^uid and l.comment_id in ^ids,
      select: l.comment_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  # §9.1: people under 18 don't see job posts.
  @doc "Under 18 (age groups under_13 and 13–18)."
  def minor?(%User{age_group: g}), do: g in @minor_age_groups

  defp feed_cursor([t, s, id, seed])
       when is_binary(t) and is_number(s) and is_integer(id) and is_integer(seed) do
    with {:ok, at} <- Pagination.cursor_time(t), do: {:ok, {at, s * 1.0, id, seed}}
  end

  defp feed_cursor(nil), do: {:ok, {Clock.now(), nil, nil, :rand.uniform(1_000_000_000)}}
  defp feed_cursor(_), do: {:error, :bad_cursor}

  @doc "The kinds this viewer may see: minors don't get jobs. No viewer: all."
  def kinds_for(kinds, viewer), do: without_jobs_for_minors(kinds, viewer)

  defp without_jobs_for_minors(kinds, %User{age_group: g}) when g in @minor_age_groups,
    do: List.delete(kinds, "job")

  defp without_jobs_for_minors(kinds, _viewer), do: kinds

  defp feed_kinds(nil), do: {:ok, Kinds.feed_default()}
  defp feed_kinds(""), do: {:ok, Kinds.feed_default()}

  defp feed_kinds(csv) when is_binary(csv) do
    kinds = csv |> String.split(",", trim: true) |> Enum.map(&String.trim/1) |> Enum.uniq()

    if kinds != [] and Enum.all?(kinds, &(&1 in Kinds.all())),
      do: {:ok, kinds},
      else:
        {:error,
         {:validation,
          %{kinds: ["must be a comma-separated list of: #{Enum.join(Kinds.all(), ", ")}"]}}}
  end

  defp feed_kinds(_), do: {:error, {:validation, %{kinds: ["is invalid"]}}}

  defp search_query(nil), do: {:ok, nil}
  defp search_query(""), do: {:ok, nil}

  defp search_query(q) when is_binary(q) do
    qn = SosBharat.Search.Synonyms.normalize(q)

    if String.length(qn) >= 2 and String.length(q) <= 100,
      do: {:ok, SosBharat.Search.tsquery(qn)},
      else: {:error, {:validation, %{q: ["must be 2-100 characters"]}}}
  end

  defp search_query(_), do: {:error, {:validation, %{q: ["is invalid"]}}}

  defp optional_geo(params) do
    case SosBharat.Geo.parse(params) do
      {:ok, g} -> {:ok, g}
      :none -> {:ok, nil}
      :error -> {:error, {:validation, %{lat: ["lat/lng are invalid"]}}}
    end
  end

  defp blank_to_nil(v) when v in [nil, ""], do: nil
  defp blank_to_nil(v) when is_binary(v), do: v
  defp blank_to_nil(_), do: nil

  # ------------------------------------------------------------------ posts

  @doc """
  A post visible to everyone (active, or closed: done but still linkable), or to its owner
  whatever the status (except deleted).
  """
  def get_post(id, viewer \\ nil) do
    with {id, ""} <- Integer.parse(to_string(id)),
         %Post{} = post <- Repo.get(Post, id) |> Repo.preload(:user) do
      cond do
        post.status in ["active", "closed"] ->
          {:ok, post}

        not is_nil(viewer) and viewer.id == post.user_id and post.status != "deleted" ->
          {:ok, post}

        SosBharat.Moderation.sees_held?(viewer, post) ->
          {:ok, post}

        true ->
          {:error, :not_found}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  def liked?(nil, _post), do: false

  def liked?(%User{id: uid}, %Post{id: pid}),
    do: Repo.exists?(from l in "post_likes", where: l.user_id == ^uid and l.post_id == ^pid)

  def user_posts(user_id, params, viewer) do
    q = from p in Post, where: p.user_id == ^user_id and p.status == "active", preload: [:user]

    with {:ok, rows, next} <- Pagination.by_id_desc(q, params) do
      liked = liked_ids(viewer, Enum.map(rows, & &1.id))
      going = going_ids(viewer, for(%Post{kind: "event", id: id} <- rows, do: id))

      {:ok,
       Enum.map(
         rows,
         &%{
           post: &1,
           liked: MapSet.member?(liked, &1.id),
           going: MapSet.member?(going, &1.id),
           distance_km: nil
         }
       ), next}
    end
  end

  def create_post(%User{} = user, params) do
    with :ok <- SosBharat.Policy.authorize(:contribute, user),
         :ok <- RateLimit.check(:posts, user.id),
         {:ok, geo} <- post_geo(user, params),
         {:ok, keys} <- media_keys(user, params["upload_ids"]),
         {:ok, business} <- business_fields(user, params["kind"] || "post"),
         {:ok, typed} <- typed_fields(user, params["kind"] || "post", params["details"], nil) do
      cs =
        %Post{
          user_id: user.id,
          geo: geo,
          media_keys: keys,
          state: user.state,
          city: user.city,
          district_code: user.district_code
        }
        |> Ecto.Changeset.change(Map.merge(business, typed))
        |> Post.changeset(params)
        |> no_phone_for_minors(user)
        |> hold_for_review()

      Repo.transaction(fn ->
        with :ok <- use_quota(user, :posts),
             {:ok, post} <- Repo.insert(cs) do
          post
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
      |> tap(fn
        {:ok, post} -> Rewards.award(user.id, "post_created", {"post", post.id})
        _ -> :ok
      end)
      |> preload_user()
    end
  end

  # §9.2: people under 18 can't put their number on a post.
  defp no_phone_for_minors(cs, user) do
    if minor?(user) and Ecto.Changeset.get_field(cs, :show_phone),
      do: Ecto.Changeset.add_error(cs, :show_phone, "isn't available under 18"),
      else: cs
  end

  # §9.1: a job post with a banned phrase (asking applicants for fees, …) waits for a moderator.
  defp hold_for_review(%Ecto.Changeset{valid?: true} = cs) do
    if Ecto.Changeset.get_field(cs, :kind) == "job" do
      text =
        "#{Ecto.Changeset.get_field(cs, :title)} #{Ecto.Changeset.get_field(cs, :body)} " <>
          inspect(Ecto.Changeset.get_field(cs, :details))

      case ModerationLists.banned_phrase_in(text) do
        nil ->
          cs

        phrase ->
          Ecto.Changeset.change(cs,
            status: "pending_review",
            review_reason: "banned_phrase: #{phrase}"
          )
      end
    else
      cs
    end
  end

  defp hold_for_review(cs), do: cs

  @reports_to_hold 3

  @doc "The author marks a post done (filled, sold, found) (§9.2)."
  def close_post(%Post{status: "active"} = post) do
    post |> Ecto.Changeset.change(status: "closed") |> Repo.update() |> preload_user()
  end

  def close_post(%Post{}),
    do: {:error, {:unprocessable, "not_open", "Only an open post can be closed."}}

  defp preload_user({:ok, post}), do: {:ok, Repo.preload(post, :user, force: true)}
  defp preload_user(other), do: other

  defp post_geo(%User{id: uid}, %{"place_id" => pid}) when not is_nil(pid) do
    case Repo.get(Place, pid) do
      %Place{user_id: ^uid, geo: geo} -> {:ok, geo}
      _ -> {:error, {:validation, %{place_id: ["is not one of your places"]}}}
    end
  end

  defp post_geo(_user, params) do
    case SosBharat.Geo.parse(params) do
      {:ok, g} -> {:ok, g}
      _ -> {:error, {:validation, %{lat: ["a location (lat/lng or place_id) is required"]}}}
    end
  end

  defp media_keys(user, ids) when is_list(ids) and length(ids) <= 4,
    do: Media.consume_uploads(user, ids, ["post"])

  defp media_keys(_user, nil), do: {:ok, []}
  defp media_keys(_user, _), do: {:error, {:validation, %{upload_ids: ["at most 4 images"]}}}

  defp business_fields(%User{id: uid}, "business") do
    case Repo.get_by(SosBharat.Commerce.Shop, user_id: uid) do
      %{status: "active"} = shop ->
        {:ok,
         %{
           business_category: shop.category,
           whatsapp: SosBharat.Commerce.Shop.public_whatsapp(shop),
           shop_id: shop.id
         }}

      _ ->
        {:error, {:unprocessable, "business_required", "Set up your shop first."}}
    end
  end

  defp business_fields(_user, _kind), do: {:ok, %{}}

  # Typed kinds: feature gate (creation only) and per-kind `details`.
  defp typed_fields(user, kind, details, existing) do
    cond do
      kind not in Kinds.all() ->
        {:error, {:validation, %{kind: ["is invalid"]}}}

      is_nil(existing) and not Kinds.enabled?(kind) ->
        {:error,
         {:unprocessable, "kind_not_enabled", "Posts of kind #{kind} are not enabled yet."}}

      true ->
        Kinds.prepare(kind, details, %{user: user, now: Clock.now(), existing: existing})
    end
  end

  def update_post(%Post{} = post, %User{} = user, params) do
    with {:ok, keys} <- maybe_media(user, post, params),
         {:ok, typed} <- typed_update(user, post, params) do
      geo_changes =
        case post_geo(user, params) do
          {:ok, g} when is_map_key(params, "lat") or is_map_key(params, "place_id") -> %{geo: g}
          _ -> %{}
        end

      post
      |> Ecto.Changeset.change(geo_changes |> Map.put(:media_keys, keys) |> Map.merge(typed))
      |> Post.changeset(Map.drop(params, ["kind"]))
      |> no_phone_for_minors(user)
      |> Repo.update()
      |> preload_user()
    end
  end

  # `details` of a typed post may be replaced (server-side counters are kept).
  defp typed_update(user, %Post{kind: kind} = post, %{"details" => details}) do
    if kind in Kinds.typed(),
      do: typed_fields(user, kind, details, post.details || %{}),
      else: {:error, {:validation, %{details: ["are only allowed for typed kinds"]}}}
  end

  defp typed_update(_user, _post, _params), do: {:ok, %{}}

  # `media_urls` are the photos to keep (as the API returned them); new uploads go after them.
  defp maybe_media(user, post, %{"media_urls" => urls} = params) when is_list(urls) do
    kept = Enum.filter(post.media_keys || [], &(Media.Storage.url(&1) in urls))

    with {:ok, added} <- media_keys(user, params["upload_ids"]) do
      if length(kept ++ added) <= 4,
        do: {:ok, kept ++ added},
        else: {:error, {:validation, %{upload_ids: ["at most 4 images"]}}}
    end
  end

  defp maybe_media(user, _post, %{"upload_ids" => ids}), do: media_keys(user, ids)
  defp maybe_media(_user, post, _), do: {:ok, post.media_keys}

  def delete_post(%Post{} = post) do
    post |> Ecto.Changeset.change(status: "deleted", deleted_at: Clock.now()) |> Repo.update()
  end

  def share_post(%Post{} = post) do
    from(p in Post, where: p.id == ^post.id) |> Repo.update_all(inc: [shares_count: 1])

    {:ok,
     "#{SosBharat.Settings.public(:share_base_url)}/link?page=sos-bharat-community-post&id=#{post.id}"}
  end

  def report_post(%Post{} = post, %User{} = user, reason) do
    reason = if is_binary(reason), do: String.trim(reason), else: ""

    if String.length(reason) in 3..500 do
      Repo.transaction(fn ->
        {n, _} =
          Repo.insert_all(
            PostReport,
            [
              %{
                post_id: post.id,
                reporter_id: user.id,
                reason: reason,
                status: "open",
                inserted_at: Clock.now(),
                updated_at: Clock.now()
              }
            ],
            on_conflict: :nothing
          )

        if n == 1 do
          from(p in Post, where: p.id == ^post.id) |> Repo.update_all(inc: [reports_count: 1])
          maybe_hold_reported(post.id)
        end

        AuditLog.record({:user, user.id}, "post.reported", {:post, post.id})
        :ok
      end)
    else
      {:error, {:validation, %{reason: ["must be 3-500 characters"]}}}
    end
  end

  # §9.1: three open reports from different people hold a post until a moderator decides.
  defp maybe_hold_reported(post_id) do
    open =
      Repo.aggregate(
        from(r in PostReport, where: r.post_id == ^post_id and r.status == "open"),
        :count
      )

    if open >= @reports_to_hold do
      from(p in Post, where: p.id == ^post_id and p.status == "active")
      |> Repo.update_all(set: [status: "pending_review", review_reason: "reports"])
    end
  end

  # ------------------------------------------------------------------ daily limits

  @usage_sql %{
    posts: """
    INSERT INTO daily_usage AS d (user_id, day, posts) VALUES ($1, $2, 1)
    ON CONFLICT (user_id, day) DO UPDATE SET posts = d.posts + 1 WHERE d.posts < $3 RETURNING d.posts
    """,
    likes: """
    INSERT INTO daily_usage AS d (user_id, day, likes) VALUES ($1, $2, 1)
    ON CONFLICT (user_id, day) DO UPDATE SET likes = d.likes + 1 WHERE d.likes < $3 RETURNING d.likes
    """,
    comments: """
    INSERT INTO daily_usage AS d (user_id, day, comments) VALUES ($1, $2, 1)
    ON CONFLICT (user_id, day) DO UPDATE SET comments = d.comments + 1 WHERE d.comments < $3
    RETURNING d.comments
    """
  }

  defp limit_for(%User{} = u, :posts), do: u.daily_post_limit
  defp limit_for(%User{} = u, :likes), do: u.daily_like_limit
  defp limit_for(%User{} = u, :comments), do: u.daily_comment_limit

  @doc "Counts one action against today's (IST) limit. Must run inside the action's transaction."
  # sobelow_skip ["SQL.Query"]
  def use_quota(%User{} = user, kind) do
    limit = limit_for(user, kind)

    if SosBharat.RateLimit.enabled?(), do: check_quota(user, kind, limit), else: :ok
  end

  # sobelow_skip ["SQL.Query"]
  defp check_quota(user, kind, limit) do
    if limit <= 0 do
      {:error, {:daily_limit, kind}}
    else
      case Repo.query!(@usage_sql[kind], [user.id, Clock.today_ist(), limit]) do
        %{num_rows: 1} -> :ok
        _ -> {:error, {:daily_limit, kind}}
      end
    end
  end

  def usage(%User{} = user) do
    day = Clock.today_ist()

    row =
      Repo.one(
        from d in "daily_usage",
          where: d.user_id == ^user.id and d.day == ^day,
          select: %{posts: d.posts, likes: d.likes, comments: d.comments}
      ) || %{posts: 0, likes: 0, comments: 0}

    %{
      day: day,
      used: row,
      limits: %{
        posts: user.daily_post_limit,
        likes: user.daily_like_limit,
        comments: user.daily_comment_limit
      }
    }
  end

  # ------------------------------------------------------------------ likes

  @doc "Idempotent like. The like, its counter and today's usage change in one transaction."
  def like(%Post{} = post, %User{} = user) do
    with :ok <- SosBharat.Policy.authorize(:contribute, user),
         :ok <- RateLimit.check(:likes, user.id) do
      Repo.transaction(fn ->
        {n, _} =
          Repo.insert_all(
            "post_likes",
            [%{post_id: post.id, user_id: user.id, inserted_at: Clock.now()}],
            on_conflict: :nothing
          )

        if n == 1 do
          case use_quota(user, :likes) do
            :ok ->
              from(p in Post, where: p.id == ^post.id) |> Repo.update_all(inc: [likes_count: 1])

            {:error, reason} ->
              Repo.rollback(reason)
          end
        end

        Repo.one(from p in Post, where: p.id == ^post.id, select: p.likes_count)
      end)
    end
  end

  def unlike(%Post{} = post, %User{} = user) do
    Repo.transaction(fn ->
      {n, _} =
        from(l in "post_likes", where: l.post_id == ^post.id and l.user_id == ^user.id)
        |> Repo.delete_all()

      if n == 1,
        do: from(p in Post, where: p.id == ^post.id) |> Repo.update_all(inc: [likes_count: -1])

      Repo.one(from p in Post, where: p.id == ^post.id, select: p.likes_count)
    end)
  end

  def likes(%Post{id: pid}, params) do
    limit = Pagination.limit(params)

    with {:ok, cursor} <- Pagination.decode(params["cursor"]),
         {:ok, cursor} <- likes_cursor(cursor) do
      q =
        from l in "post_likes",
          join: u in User,
          on: u.id == l.user_id,
          where: l.post_id == ^pid,
          order_by: [desc: l.inserted_at, desc: l.user_id],
          limit: ^(limit + 1),
          select: %{user_id: u.id, user: u, at: l.inserted_at}

      q =
        case cursor do
          [at, uid] ->
            where(q, [l], l.inserted_at < ^at or (l.inserted_at == ^at and l.user_id < ^uid))

          _ ->
            q
        end

      Pagination.page(Repo.all(q), limit, &[DateTime.to_iso8601(&1.at), &1.user_id])
    end
  end

  defp likes_cursor(nil), do: {:ok, nil}

  defp likes_cursor([at, uid]) when is_binary(at) and is_integer(uid) do
    with {:ok, at} <- Pagination.cursor_time(at), do: {:ok, [at, uid]}
  end

  defp likes_cursor(_), do: {:error, :bad_cursor}

  # ------------------------------------------------------------------ comments

  def list_comments(%Post{id: pid}, params) do
    parent = params["parent_id"]

    q =
      from c in Comment,
        where: c.post_id == ^pid and c.status == "active",
        preload: [:user]

    q =
      case parent && Integer.parse(to_string(parent)) do
        {id, ""} -> where(q, [c], c.parent_id == ^id)
        _ -> where(q, [c], is_nil(c.parent_id))
      end

    Pagination.by_id_desc(q, params)
  end

  def create_comment(%Post{} = post, %User{} = user, params) do
    with :ok <- SosBharat.Policy.authorize(:contribute, user),
         :ok <- RateLimit.check(:comments, user.id),
         {:ok, parent_id} <- comment_parent(post, params["parent_id"]) do
      cs =
        %Comment{post_id: post.id, user_id: user.id, parent_id: parent_id}
        |> Comment.changeset(params)

      Repo.transaction(fn ->
        with :ok <- use_quota(user, :comments),
             {:ok, c} <- Repo.insert(cs) do
          from(p in Post, where: p.id == ^post.id) |> Repo.update_all(inc: [comments_count: 1])

          if parent_id,
            do:
              from(p in Comment, where: p.id == ^parent_id)
              |> Repo.update_all(inc: [replies_count: 1])

          Repo.preload(c, :user)
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  defp comment_parent(_post, nil), do: {:ok, nil}

  defp comment_parent(%Post{id: pid}, parent_id) do
    case Repo.get(Comment, parent_id) do
      %Comment{post_id: ^pid, parent_id: nil, status: "active", id: id} -> {:ok, id}
      _ -> {:error, {:validation, %{parent_id: ["must be a top-level comment of this post"]}}}
    end
  end

  def get_comment(id) do
    case Integer.parse(to_string(id)) do
      {id, ""} ->
        case Repo.get(Comment, id) do
          %Comment{status: "active"} = c -> {:ok, c}
          _ -> {:error, :not_found}
        end

      _ ->
        {:error, :not_found}
    end
  end

  def delete_comment(%Comment{} = c) do
    Repo.transaction(fn ->
      c = c |> Ecto.Changeset.change(status: "deleted") |> Repo.update!()
      from(p in Post, where: p.id == ^c.post_id) |> Repo.update_all(inc: [comments_count: -1])

      if c.parent_id,
        do:
          from(p in Comment, where: p.id == ^c.parent_id)
          |> Repo.update_all(inc: [replies_count: -1])

      c
    end)
  end

  def like_comment(%Comment{} = c, %User{} = user) do
    with :ok <- SosBharat.Policy.authorize(:contribute, user),
         :ok <- RateLimit.check(:likes, user.id) do
      Repo.transaction(fn ->
        {n, _} =
          Repo.insert_all(
            "comment_likes",
            [%{comment_id: c.id, user_id: user.id, inserted_at: Clock.now()}],
            on_conflict: :nothing
          )

        if n == 1 do
          case use_quota(user, :likes) do
            :ok ->
              from(x in Comment, where: x.id == ^c.id) |> Repo.update_all(inc: [likes_count: 1])

            {:error, reason} ->
              Repo.rollback(reason)
          end
        end

        Repo.one(from x in Comment, where: x.id == ^c.id, select: x.likes_count)
      end)
    end
  end

  def unlike_comment(%Comment{} = c, %User{} = user) do
    Repo.transaction(fn ->
      {n, _} =
        from(l in "comment_likes", where: l.comment_id == ^c.id and l.user_id == ^user.id)
        |> Repo.delete_all()

      if n == 1,
        do: from(x in Comment, where: x.id == ^c.id) |> Repo.update_all(inc: [likes_count: -1])

      Repo.one(from x in Comment, where: x.id == ^c.id, select: x.likes_count)
    end)
  end

  # ------------------------------------------------------------------ digest

  @doc "Pushes a like/comment digest to authors with activity since `since`."
  def activity_digest(since) do
    likes =
      from(l in "post_likes",
        join: p in Post,
        on: p.id == l.post_id,
        where: l.inserted_at >= ^since and l.user_id != p.user_id,
        group_by: p.user_id,
        select: {p.user_id, count()}
      )
      |> Repo.all()
      |> Map.new()

    comments =
      from(c in Comment,
        join: p in Post,
        on: p.id == c.post_id,
        where: c.inserted_at >= ^since and c.user_id != p.user_id,
        group_by: p.user_id,
        select: {p.user_id, count()}
      )
      |> Repo.all()
      |> Map.new()

    authors = Map.keys(likes) ++ Map.keys(comments)

    Enum.uniq(authors)
    |> Enum.each(fn uid ->
      Notifications.push(
        uid,
        "New activity",
        "You received #{likes[uid] || 0} likes and #{comments[uid] || 0} comments on your posts",
        %{type: "post_activity", route: "/profile/#{uid}"}
      )
    end)

    length(Enum.uniq(authors))
  end
end
