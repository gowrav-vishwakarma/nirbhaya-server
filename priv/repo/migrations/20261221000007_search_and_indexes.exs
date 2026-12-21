defmodule SosBharat.Repo.Migrations.SearchAndIndexes do
  @moduledoc """
  Nearby search (docs/api.md §7) and the performance audit (§7.3).

  * `pg_trgm`; SQL helpers `sb_norm` (normalised text), `sb_distance_factor` (the feed's distance
    curve, in metres) and `sb_hours_open` (opening hours, same rules as `Commerce.Hours`).
  * Stored generated `title_norm`/`name_norm` and weighted `search` tsvectors (`simple` config)
    on catalog_items and shops, with GIN (tsvector) and GIN trigram indexes.
  * `search_synonyms` (term -> canonical), seeded with common en/hi/gu/Hinglish goods.
  * Indexes for the hot queries: partial GiST on active shops/posts, newest-first active posts,
    alerts inbox, admin lists, lower(city)/lower(state), trigram on users.name/phone, and every
    foreign key that had none.
  """
  use Ecto.Migration

  def up do
    execute("CREATE EXTENSION IF NOT EXISTS pg_trgm")

    execute("""
    CREATE FUNCTION sb_norm(t text) RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $$
      SELECT btrim(regexp_replace(lower(t), '[[:punct:][:space:]।॥]+', ' ', 'g'))
    $$
    """)

    execute("""
    CREATE FUNCTION sb_distance_factor(dist_m float8) RETURNS float8
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT CASE WHEN dist_m IS NULL THEN 1.0
                  WHEN dist_m <= 1000 THEN 1.5 WHEN dist_m <= 5000 THEN 1.3
                  WHEN dist_m <= 10000 THEN 1.1
                  ELSE GREATEST(0.5, 1 - dist_m / 1000000.0) END
    $$
    """)

    # Opening hours in Asia/Kolkata (UTC+05:30, no DST): {} = always open, a missing day = closed.
    execute("""
    CREATE FUNCTION sb_hours_open(hours jsonb, at timestamptz) RETURNS boolean
    LANGUAGE sql STABLE PARALLEL SAFE AS $$
      WITH l AS (SELECT (at AT TIME ZONE 'UTC') + interval '5 hours 30 minutes' AS ts)
      SELECT hours IS NULL OR hours = '{}'::jsonb OR EXISTS (
        SELECT 1 FROM l, jsonb_array_elements(
          CASE WHEN jsonb_typeof(hours -> ((ARRAY['mon','tue','wed','thu','fri','sat','sun'])[extract(isodow FROM l.ts)::int])) = 'array'
               THEN hours -> ((ARRAY['mon','tue','wed','thu','fri','sat','sun'])[extract(isodow FROM l.ts)::int])
               ELSE '[]'::jsonb END) r
        WHERE extract(hour FROM l.ts) * 60 + extract(minute FROM l.ts)
                >= split_part(r ->> 0, ':', 1)::int * 60 + split_part(r ->> 0, ':', 2)::int
          AND extract(hour FROM l.ts) * 60 + extract(minute FROM l.ts)
                < split_part(r ->> 1, ':', 1)::int * 60 + split_part(r ->> 1, ':', 2)::int)
    $$
    """)

    # ---------------------------------------------------------------- catalog items
    execute(
      "ALTER TABLE catalog_items ADD COLUMN title_norm text GENERATED ALWAYS AS (sb_norm(title)) STORED"
    )

    execute("""
    ALTER TABLE catalog_items ADD COLUMN search tsvector GENERATED ALWAYS AS (
      setweight(to_tsvector('simple', coalesce(sb_norm(title), '')), 'A') ||
      setweight(to_tsvector('simple', coalesce(sb_norm(unit_label), '')), 'B') ||
      setweight(to_tsvector('simple', coalesce(sb_norm(description), '')), 'C')
    ) STORED
    """)

    create index(:catalog_items, [:search], using: :gin)

    execute(
      "CREATE INDEX catalog_items_title_trgm_index ON catalog_items USING gin (title_norm gin_trgm_ops)"
    )

    create index(:catalog_items, [:shop_id],
             where: "status = 'active'",
             name: :catalog_items_active_shop_index
           )

    # ---------------------------------------------------------------- shops
    execute(
      "ALTER TABLE shops ADD COLUMN name_norm text GENERATED ALWAYS AS (sb_norm(name)) STORED"
    )

    execute("""
    ALTER TABLE shops ADD COLUMN search tsvector GENERATED ALWAYS AS (
      setweight(to_tsvector('simple', coalesce(sb_norm(name), '')), 'A') ||
      setweight(to_tsvector('simple', coalesce(sb_norm(replace(category, '_', ' ')), '')), 'B') ||
      setweight(to_tsvector('simple', coalesce(sb_norm(description), '')), 'C')
    ) STORED
    """)

    create index(:shops, [:search], using: :gin)
    execute("CREATE INDEX shops_name_trgm_index ON shops USING gin (name_norm gin_trgm_ops)")
    drop index(:shops, [:geo])

    create index(:shops, [:geo],
             using: :gist,
             where: "status = 'active'",
             name: :shops_active_geo_index
           )

    # ---------------------------------------------------------------- synonyms
    create table(:search_synonyms) do
      add :term, :string, size: 80, null: false
      add :canonical, :string, size: 80, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:search_synonyms, [:term])
    create index(:search_synonyms, [:canonical])

    flush()

    now = DateTime.utc_now()

    rows =
      for {term, canonical} <- SosBharat.Search.Synonyms.defaults(),
          do: %{term: term, canonical: canonical, inserted_at: now, updated_at: now}

    repo().insert_all("search_synonyms", rows, on_conflict: :nothing)

    # ---------------------------------------------------------------- posts (feed, search)
    drop index(:posts, [:geo])

    create index(:posts, [:geo],
             using: :gist,
             where: "status = 'active'",
             name: :posts_active_geo_index
           )

    # Neighbourhood stats filter by cell + recency, never by kind; with kind in the key the
    # planner kept AND-ing a full scan of this index into unrelated kind filters.
    drop index(:posts, [:cell, :kind, :inserted_at])

    create index(:posts, [:cell, :inserted_at],
             where: "status = 'active'",
             name: :posts_active_cell_index
           )

    execute(
      "CREATE INDEX posts_market_search_index ON posts USING gin (search) WHERE status = 'active' AND kind IN ('business', 'offer')"
    )

    execute(
      "CREATE INDEX posts_active_recent_index ON posts (inserted_at DESC, id DESC) WHERE status = 'active'"
    )

    # ---------------------------------------------------------------- inboxes and admin lists
    drop index(:sos_alerts, [:recipient_id, :status])
    create index(:sos_alerts, [:recipient_id, :id])

    create index(:sos_alerts, [:recipient_id],
             where: "status = 'sent'",
             name: :sos_alerts_unread_index
           )

    create index(:sos_events, [:status, :id])
    create index(:orders, [:status, :id])
    create index(:orders, [:shop_id, :id])
    create index(:posts, [:status, :id])

    drop index(:users, [:city])
    drop index(:users, [:state])
    execute("CREATE INDEX users_lower_city_index ON users (lower(city))")
    execute("CREATE INDEX users_lower_state_index ON users (lower(state))")
    execute("CREATE INDEX users_name_trgm_index ON users USING gin (name gin_trgm_ops)")
    execute("CREATE INDEX users_phone_trgm_index ON users USING gin (phone gin_trgm_ops)")
    create index(:users, [:status, :id])

    # ---------------------------------------------------------------- foreign keys without an index
    create index(:refresh_tokens, [:replaced_by_id], where: "replaced_by_id IS NOT NULL")
    create index(:admin_refresh_tokens, [:replaced_by_id], where: "replaced_by_id IS NOT NULL")
    create index(:sos_events, [:trigger_device_id], where: "trigger_device_id IS NOT NULL")
    create index(:sos_feedback, [:giver_id])
    create index(:calls, [:sos_event_id], where: "sos_event_id IS NOT NULL")
    create index(:comments, [:parent_id], where: "parent_id IS NOT NULL")
    create index(:comment_likes, [:user_id])
    create index(:admins, [:role_id])
    create index(:post_reports, [:reporter_id])
    create index(:post_reports, [:resolved_by_id], where: "resolved_by_id IS NOT NULL")
    create index(:shop_reviews, [:buyer_id])
  end

  def down do
    for {t, c} <- [
          shop_reviews: :buyer_id,
          post_reports: :resolved_by_id,
          post_reports: :reporter_id,
          admins: :role_id,
          comment_likes: :user_id,
          comments: :parent_id,
          calls: :sos_event_id,
          sos_feedback: :giver_id,
          sos_events: :trigger_device_id,
          admin_refresh_tokens: :replaced_by_id,
          refresh_tokens: :replaced_by_id
        ],
        do: drop(index(t, [c]))

    drop index(:users, [:status, :id])
    execute("DROP INDEX users_phone_trgm_index")
    execute("DROP INDEX users_name_trgm_index")
    execute("DROP INDEX users_lower_state_index")
    execute("DROP INDEX users_lower_city_index")
    create index(:users, [:state])
    create index(:users, [:city])

    drop index(:posts, [:status, :id])
    drop index(:orders, [:shop_id, :id])
    drop index(:orders, [:status, :id])
    drop index(:sos_events, [:status, :id])
    execute("DROP INDEX sos_alerts_unread_index")
    drop index(:sos_alerts, [:recipient_id, :id])
    create index(:sos_alerts, [:recipient_id, :status])

    execute("DROP INDEX posts_active_recent_index")
    execute("DROP INDEX posts_market_search_index")
    execute("DROP INDEX posts_active_cell_index")
    create index(:posts, [:cell, :kind, :inserted_at])
    execute("DROP INDEX posts_active_geo_index")
    create index(:posts, [:geo], using: :gist)

    drop table(:search_synonyms)

    execute("DROP INDEX shops_active_geo_index")
    create index(:shops, [:geo], using: :gist)
    execute("ALTER TABLE shops DROP COLUMN search, DROP COLUMN name_norm")

    execute("ALTER TABLE catalog_items DROP COLUMN search, DROP COLUMN title_norm")

    execute("DROP INDEX IF EXISTS catalog_items_active_shop_index")
    execute("DROP FUNCTION sb_hours_open(jsonb, timestamptz)")
    execute("DROP FUNCTION sb_distance_factor(float8)")
    execute("DROP FUNCTION sb_norm(text)")
  end
end
