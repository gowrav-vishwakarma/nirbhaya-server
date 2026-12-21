defmodule SosBharat.Repo.Migrations.LocalCommerce do
  @moduledoc """
  Local commerce (docs/api.md §5): shops, catalog sections, priced catalog items, orders with
  delivery/pickup and a status machine, shop reviews.

  Data migration: `users.business` (+ the user's business place) becomes a shop, old catalog
  items move to that shop (no price), old orders are converted. A volunteer's business place
  also becomes a volunteer place when the place rules allow it. Then `users.business`, the
  remaining business places and the old tables are dropped.
  """
  use Ecto.Migration

  @geo :"geography(Point,4326)"

  defp enum(table, column, values) do
    list = Enum.map_join(values, ",", &"'#{&1}'")
    create constraint(table, :"#{table}_#{column}_check", check: "#{column} IN (#{list})")
  end

  def up do
    # ---------------------------------------------------------------- shops
    create table(:shops) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, size: 100, null: false
      add :slug, :string, size: 120, null: false
      add :category, :text
      add :description, :string, size: 1000
      add :logo_key, :text
      add :cover_key, :text
      add :whatsapp, :string, size: 20
      add :phone_public, :boolean, null: false, default: false
      add :geo, @geo, null: false
      add :place_name, :string, size: 100
      add :address_text, :string, size: 300
      add :opening_hours, :map, null: false, default: %{}
      add :is_paused, :boolean, null: false, default: false
      add :accepting_orders, :boolean, null: false, default: true
      add :does_delivery, :boolean, null: false, default: false
      add :delivery_range_m, :integer, null: false, default: 2000
      add :delivery_charge, :map, null: false, default: %{"type" => "free"}
      add :min_order_paise, :integer, null: false, default: 0
      add :delivery_eta_text, :string, size: 40
      add :delivery_note, :string, size: 300
      add :pickup_available, :boolean, null: false, default: true
      add :upi_id, :string, size: 100
      add :accepts_cash, :boolean, null: false, default: true
      add :rating_avg, :float, null: false, default: 0.0
      add :rating_count, :integer, null: false, default: 0
      add :orders_count, :integer, null: false, default: 0
      add :status, :text, null: false, default: "active"
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:shops, [:user_id])
    create unique_index(:shops, [:slug])
    create index(:shops, [:geo], using: :gist)
    create index(:shops, [:category])
    enum(:shops, :status, ~w(active hidden blocked))

    create constraint(:shops, :shops_delivery_range_check,
             check: "delivery_range_m BETWEEN 100 AND 20000"
           )

    create constraint(:shops, :shops_min_order_check, check: "min_order_paise >= 0")

    # Businesses of v3 users so far: users.business + their business place (else any place).
    execute("""
    INSERT INTO shops (id, user_id, name, slug, category, whatsapp, geo, place_name,
                       does_delivery, delivery_range_m, delivery_note, inserted_at, updated_at)
    SELECT u.id, u.id, left(u.business->>'name', 100),
           trim(both '-' from lower(regexp_replace(coalesce(u.business->>'name', 'shop'), '[^a-zA-Z0-9]+', '-', 'g'))) || '-' || u.id,
           u.business->>'category', u.business->>'whatsapp', p.geo, p.name,
           coalesce((u.business->>'does_delivery')::boolean, false),
           least(greatest(coalesce((u.business->>'delivery_range_m')::int, 2000), 100), 20000),
           left(u.business->>'delivery_text', 300), now(), now()
    FROM users u
    JOIN LATERAL (
      SELECT geo, name FROM places WHERE user_id = u.id
      ORDER BY (kind = 'business') DESC, id LIMIT 1
    ) p ON true
    WHERE u.business IS NOT NULL AND coalesce(u.business->>'name', '') <> ''
    """)

    execute(
      "SELECT setval(pg_get_serial_sequence('shops', 'id'), GREATEST((SELECT COALESCE(MAX(id), 0) FROM shops), 1))"
    )

    # ---------------------------------------------------------------- catalog
    create table(:catalog_sections) do
      add :shop_id, references(:shops, on_delete: :delete_all), null: false
      add :name, :string, size: 60, null: false
      add :position, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create index(:catalog_sections, [:shop_id, :position])

    rename table(:catalog_items), to: table(:catalog_items_v0)
    execute("ALTER INDEX catalog_items_pkey RENAME TO catalog_items_v0_pkey")
    execute("ALTER SEQUENCE catalog_items_id_seq RENAME TO catalog_items_v0_id_seq")

    execute(
      "ALTER INDEX catalog_items_user_id_position_index RENAME TO catalog_items_v0_user_id_position_index"
    )

    execute(
      "ALTER TABLE catalog_items_v0 RENAME CONSTRAINT catalog_items_user_id_fkey TO catalog_items_v0_user_id_fkey"
    )

    create table(:catalog_items) do
      add :shop_id, references(:shops, on_delete: :delete_all), null: false
      add :section_id, references(:catalog_sections, on_delete: :nilify_all)
      add :title, :string, size: 120, null: false
      add :description, :string, size: 1000
      add :image_keys, {:array, :text}, null: false, default: []
      add :price_paise, :integer
      add :mrp_paise, :integer
      add :unit_label, :string, size: 40
      add :in_stock, :boolean, null: false, default: true
      add :max_per_order, :integer
      add :position, :integer, null: false, default: 0
      add :status, :text, null: false, default: "active"
      timestamps(type: :utc_datetime_usec)
    end

    create index(:catalog_items, [:shop_id, :position])
    create index(:catalog_items, [:section_id])
    enum(:catalog_items, :status, ~w(active hidden))

    create constraint(:catalog_items, :catalog_items_price_check,
             check: "price_paise IS NULL OR price_paise >= 0"
           )

    execute("""
    INSERT INTO catalog_items (id, shop_id, title, image_keys, position, inserted_at, updated_at)
    SELECT c.id, s.id, left(c.title, 120),
           CASE WHEN c.image_key IS NULL THEN '{}'::text[] ELSE ARRAY[c.image_key] END,
           c.position, c.inserted_at, c.updated_at
    FROM catalog_items_v0 c JOIN shops s ON s.user_id = c.user_id
    """)

    execute(
      "SELECT setval(pg_get_serial_sequence('catalog_items', 'id'), GREATEST((SELECT COALESCE(MAX(id), 0) FROM catalog_items), 1))"
    )

    drop table(:catalog_items_v0)

    # ---------------------------------------------------------------- orders
    rename table(:orders), to: table(:orders_v0)
    execute("ALTER INDEX orders_pkey RENAME TO orders_v0_pkey")
    execute("ALTER SEQUENCE orders_id_seq RENAME TO orders_v0_id_seq")
    execute("DROP INDEX IF EXISTS orders_buyer_id_id_index")
    execute("DROP INDEX IF EXISTS orders_seller_id_id_index")
    execute("ALTER TABLE orders_v0 DROP CONSTRAINT IF EXISTS orders_status_check")

    execute(
      "ALTER TABLE orders_v0 RENAME CONSTRAINT orders_buyer_id_fkey TO orders_v0_buyer_id_fkey"
    )

    execute(
      "ALTER TABLE orders_v0 RENAME CONSTRAINT orders_seller_id_fkey TO orders_v0_seller_id_fkey"
    )

    create table(:orders) do
      add :number, :string, size: 24, null: false
      add :buyer_id, references(:users, on_delete: :delete_all), null: false
      # Kept when the shop is deleted, so buyers keep their history.
      add :shop_id, references(:shops, on_delete: :nilify_all)
      add :seller_id, references(:users, on_delete: :nilify_all)
      add :shop_name, :string, size: 100, null: false
      add :items, :jsonb, null: false, default: fragment("'[]'::jsonb")
      add :fulfilment, :text, null: false, default: "delivery"
      add :delivery_address_text, :string, size: 300
      add :delivery_geo, @geo
      add :distance_m, :integer
      add :subtotal_paise, :integer
      add :delivery_charge_paise, :integer
      add :total_paise, :integer
      add :payment_method, :text, null: false, default: "cash"
      add :buyer_note, :string, size: 500
      add :status, :text, null: false, default: "placed"
      add :status_history, :jsonb, null: false, default: fragment("'[]'::jsonb")
      add :cancel_reason, :string, size: 300
      add :idempotency_key, :string, size: 128
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:orders, [:number])

    create unique_index(:orders, [:buyer_id, :idempotency_key],
             where: "idempotency_key IS NOT NULL"
           )

    create index(:orders, [:shop_id, :status])
    create index(:orders, [:buyer_id, :id])
    create index(:orders, [:seller_id, :id])
    enum(:orders, :fulfilment, ~w(delivery pickup))
    enum(:orders, :payment_method, ~w(cash upi))

    enum(:orders, :status, ~w(placed accepted rejected preparing out_for_delivery ready_for_pickup
      delivered picked_up cancelled_by_buyer cancelled_by_shop))

    execute("""
    INSERT INTO orders (id, number, buyer_id, shop_id, seller_id, shop_name, items, status,
                        status_history, inserted_at, updated_at)
    SELECT o.id, 'SB-' || to_char(o.inserted_at, 'YY') || '-' || lpad(o.id::text, 6, '0'),
           o.buyer_id, s.id, o.seller_id, s.name,
           coalesce((SELECT jsonb_agg(jsonb_build_object(
                        'catalog_item_id', i->'catalog_item_id', 'title', i->>'title',
                        'unit_label', NULL, 'qty', 1, 'unit_price_paise', NULL, 'note', i->>'note'))
                     FROM jsonb_array_elements(o.items) i), '[]'::jsonb),
           CASE o.status WHEN 'pending' THEN 'placed' WHEN 'cancelled_by_seller' THEN 'cancelled_by_shop'
                         ELSE o.status END,
           '[]'::jsonb, o.inserted_at, o.updated_at
    FROM orders_v0 o JOIN shops s ON s.user_id = o.seller_id
    """)

    execute(
      "SELECT setval(pg_get_serial_sequence('orders', 'id'), GREATEST((SELECT COALESCE(MAX(id), 0) FROM orders), 1))"
    )

    drop table(:orders_v0)

    # ---------------------------------------------------------------- reviews
    create table(:shop_reviews) do
      add :shop_id, references(:shops, on_delete: :delete_all), null: false
      add :order_id, references(:orders, on_delete: :delete_all), null: false
      add :buyer_id, references(:users, on_delete: :delete_all), null: false
      add :rating, :integer, null: false
      add :text, :string, size: 500
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:shop_reviews, [:order_id])
    create index(:shop_reviews, [:shop_id, :id])
    create constraint(:shop_reviews, :shop_reviews_rating_check, check: "rating BETWEEN 1 AND 5")

    # ---------------------------------------------------------------- links and clean-up
    alter table(:posts) do
      add :shop_id, references(:shops, on_delete: :nilify_all)
    end

    execute(
      "UPDATE posts p SET shop_id = s.id FROM shops s WHERE p.kind = 'business' AND s.user_id = p.user_id"
    )

    create index(:posts, [:shop_id])

    # A business place of a volunteer also stays a volunteer place ("<shop> (shop)"), following
    # the create_place rules: fewer than 3 volunteer places and none within 500 m. v2 counted
    # business locations for SOS proximity, so shop owners keep their coverage.
    execute(SosBharat.Safety.business_places_to_volunteer_sql())

    execute("DELETE FROM places WHERE kind = 'business'")

    alter table(:users) do
      remove :business
    end

    # Uploads for shop logos and covers.
    execute("ALTER TABLE uploads DROP CONSTRAINT uploads_purpose_check")

    execute(
      "ALTER TABLE uploads ADD CONSTRAINT uploads_purpose_check CHECK (purpose IN ('avatar','post','catalog','shop','sos_recording','news'))"
    )
  end

  def down do
    raise Ecto.MigrationError,
      message: "local commerce migration is not reversible (data was moved)"
  end
end
