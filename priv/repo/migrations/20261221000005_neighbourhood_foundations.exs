defmodule SosBharat.Repo.Migrations.NeighbourhoodFoundations do
  @moduledoc """
  Data foundations for the neighbourhood plan (docs/product-plan.md), so v3.1 needs no data
  migration:

  * `cell` = `ST_GeoHash(geo::geometry, 6)` as a STORED generated column on posts, places, shops
    and sos_events (ST_GeoHash is IMMUTABLE, so PostgreSQL 17 / PostGIS 3.5 accept it).
  * Typed posts: new kinds, `details` jsonb, `expires_at`.
  * `post_reactions` (confirm / upvote / rsvp), used by the alert, issue and event kinds later.
  """
  use Ecto.Migration

  @cell_tables ~w(posts places shops sos_events)

  def up do
    for t <- @cell_tables do
      execute(
        "ALTER TABLE #{t} ADD COLUMN cell text GENERATED ALWAYS AS (ST_GeoHash(geo::geometry, 6)) STORED"
      )
    end

    create index(:posts, [:cell, :kind, :inserted_at])
    create index(:places, [:cell])
    create index(:shops, [:cell])
    create index(:sos_events, [:cell])

    alter table(:posts) do
      add :details, :map, null: false, default: %{}
      add :expires_at, :utc_datetime_usec
    end

    create index(:posts, [:expires_at], where: "expires_at IS NOT NULL")

    execute("ALTER TABLE posts DROP CONSTRAINT posts_kind_check")

    execute("""
    ALTER TABLE posts ADD CONSTRAINT posts_kind_check CHECK (kind IN
      ('post','business','testimonial','job','help','classified','offer','alert','issue','event','request'))
    """)

    create table(:post_reactions) do
      add :post_id, references(:posts, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :kind, :text, null: false
      add :inserted_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create unique_index(:post_reactions, [:post_id, :user_id, :kind])
    create index(:post_reactions, [:user_id])

    create constraint(:post_reactions, :post_reactions_kind_check,
             check: "kind IN ('confirm','upvote','rsvp')"
           )
  end

  def down do
    drop table(:post_reactions)
    execute("DELETE FROM posts WHERE kind NOT IN ('post','business','testimonial')")
    execute("ALTER TABLE posts DROP CONSTRAINT posts_kind_check")

    execute(
      "ALTER TABLE posts ADD CONSTRAINT posts_kind_check CHECK (kind IN ('post','business','testimonial'))"
    )

    alter table(:posts) do
      remove :details
      remove :expires_at
    end

    for t <- @cell_tables, do: execute("ALTER TABLE #{t} DROP COLUMN cell")
  end
end
