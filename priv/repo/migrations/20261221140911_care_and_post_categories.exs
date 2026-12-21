defmodule SosBharat.Repo.Migrations.CareAndPostCategories do
  @moduledoc """
  docs/api.md §9 (simplified v3.0): post categories as data, banned phrases, "show my number on
  this post", daily check-in and safe trips.
  """
  use Ecto.Migration

  def change do
    # ---------------------------------------------------------------- posts
    # pending_review: held for a moderator (banned phrase on a job, or 3 reports).
    # closed: the author marked it done (filled, sold, found).
    execute(
      "ALTER TABLE posts DROP CONSTRAINT posts_status_check",
      "ALTER TABLE posts ADD CONSTRAINT posts_status_check CHECK (status IN ('active','hidden','deleted'))"
    )

    execute(
      "ALTER TABLE posts ADD CONSTRAINT posts_status_check CHECK (status IN ('active','hidden','deleted','pending_review','closed'))",
      "ALTER TABLE posts DROP CONSTRAINT posts_status_check"
    )

    alter table(:posts) do
      add :review_reason, :string
      # Show the author's verified number (Call / WhatsApp) on this post (§9.2).
      add :show_phone, :boolean, null: false, default: false
    end

    # Admin pending-review queue.
    create index(:posts, [:inserted_at],
             where: "status = 'pending_review'",
             name: :posts_pending_review_index
           )

    # Category filter in the feed and admin (details->>'category').
    execute(
      "CREATE INDEX posts_kind_category_index ON posts (kind, (details->>'category'), inserted_at DESC) WHERE status = 'active'",
      "DROP INDEX posts_kind_category_index"
    )

    # Categories per kind, editable in admin, with en/hi/gu names.
    create table(:post_categories) do
      add :kind, :string, null: false
      add :key, :string, null: false
      add :names, :map, null: false, default: %{}
      add :position, :integer, null: false, default: 0
      add :active, :boolean, null: false, default: true
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:post_categories, [:kind, :key])

    # Default categories (editable in admin).
    execute(
      """
      INSERT INTO post_categories (kind, key, names, position, active, inserted_at, updated_at) VALUES
      ('job', 'domestic_help', '{"en": "Domestic help", "hi": "घरेलू काम", "gu": "ઘરકામ"}'::jsonb, 0, true, now(), now()),
      ('job', 'driver', '{"en": "Driver", "hi": "ड्राइवर", "gu": "ડ્રાઇવર"}'::jsonb, 1, true, now(), now()),
      ('job', 'delivery', '{"en": "Delivery", "hi": "डिलीवरी", "gu": "ડિલિવરી"}'::jsonb, 2, true, now(), now()),
      ('job', 'shop_assistant', '{"en": "Shop assistant", "hi": "दुकान सहायक", "gu": "દુકાન સહાયક"}'::jsonb, 3, true, now(), now()),
      ('job', 'cook', '{"en": "Cook", "hi": "रसोइया", "gu": "રસોઈયા"}'::jsonb, 4, true, now(), now()),
      ('job', 'security', '{"en": "Security guard", "hi": "सुरक्षा गार्ड", "gu": "સિક્યોરિટી ગાર્ડ"}'::jsonb, 5, true, now(), now()),
      ('job', 'construction', '{"en": "Construction", "hi": "निर्माण कार्य", "gu": "બાંધકામ"}'::jsonb, 6, true, now(), now()),
      ('job', 'skilled_trade', '{"en": "Skilled trade", "hi": "कुशल कारीगर", "gu": "કુશળ કારીગર"}'::jsonb, 7, true, now(), now()),
      ('job', 'tutor', '{"en": "Tutor", "hi": "ट्यूटर", "gu": "ટ્યુટર"}'::jsonb, 8, true, now(), now()),
      ('job', 'teaching', '{"en": "Teaching", "hi": "शिक्षण", "gu": "શિક્ષણ"}'::jsonb, 9, true, now(), now()),
      ('job', 'office', '{"en": "Office job", "hi": "ऑफिस की नौकरी", "gu": "ઓફિસની નોકરી"}'::jsonb, 10, true, now(), now()),
      ('job', 'sales', '{"en": "Sales and marketing", "hi": "बिक्री और मार्केटिंग", "gu": "વેચાણ અને માર્કેટિંગ"}'::jsonb, 11, true, now(), now()),
      ('job', 'healthcare', '{"en": "Healthcare", "hi": "स्वास्थ्य सेवा", "gu": "આરોગ્ય સેવા"}'::jsonb, 12, true, now(), now()),
      ('job', 'it_software', '{"en": "IT and software", "hi": "आईटी और सॉफ़्टवेयर", "gu": "આઈટી અને સૉફ્ટવેર"}'::jsonb, 13, true, now(), now()),
      ('job', 'other', '{"en": "Other", "hi": "अन्य", "gu": "અન્ય"}'::jsonb, 14, true, now(), now()),
      ('help', 'blood', '{"en": "Blood needed", "hi": "खून चाहिए", "gu": "લોહીની જરૂર"}'::jsonb, 0, true, now(), now()),
      ('help', 'ride', '{"en": "Ride to hospital", "hi": "अस्पताल तक सवारी", "gu": "હોસ્પિટલ સુધી સવારી"}'::jsonb, 1, true, now(), now()),
      ('help', 'medicine', '{"en": "Medicine pickup", "hi": "दवा लाना", "gu": "દવા લાવવી"}'::jsonb, 2, true, now(), now()),
      ('help', 'elderly', '{"en": "Elderly care", "hi": "बुज़ुर्गों की मदद", "gu": "વૃદ્ધોની મદદ"}'::jsonb, 3, true, now(), now()),
      ('help', 'childcare', '{"en": "Childcare", "hi": "बच्चों की देखभाल", "gu": "બાળકોની સંભાળ"}'::jsonb, 4, true, now(), now()),
      ('help', 'errand', '{"en": "Errand", "hi": "छोटा काम", "gu": "નાનું કામ"}'::jsonb, 5, true, now(), now()),
      ('help', 'lost_found', '{"en": "Lost and found", "hi": "खोया-पाया", "gu": "ખોવાયેલું-મળેલું"}'::jsonb, 6, true, now(), now()),
      ('help', 'pet', '{"en": "Pet help", "hi": "पालतू जानवर की मदद", "gu": "પાલતુ પ્રાણીની મદદ"}'::jsonb, 7, true, now(), now()),
      ('help', 'other', '{"en": "Other", "hi": "अन्य", "gu": "અન્ય"}'::jsonb, 8, true, now(), now())
      """,
      "DELETE FROM post_categories"
    )

    # Phrases that hold a job post for review (fees from applicants, …), any language.
    create table(:banned_phrases) do
      add :phrase, :string, null: false
      add :note, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:banned_phrases, ["lower(phrase)"], name: :banned_phrases_phrase_index)

    # ---------------------------------------------------------------- daily check-in
    create table(:checkin_schedules, primary_key: false) do
      add :user_id, references(:users, on_delete: :delete_all), primary_key: true
      add :enabled, :boolean, null: false, default: true
      add :window_start, :time, null: false
      add :deadline, :time, null: false
      # ISO weekdays 1 (Mon) .. 7 (Sun).
      add :days, {:array, :integer}, null: false, default: [1, 2, 3, 4, 5, 6, 7]
      add :notify_contact_ids, {:array, :bigint}, null: false, default: []
      add :share_last_location, :boolean, null: false, default: false
      add :paused_until, :date
      timestamps(type: :utc_datetime_usec)
    end

    create index(:checkin_schedules, [:window_start], where: "enabled")

    # One row per user per local day: reminders sent, OK, or missed.
    create table(:checkins) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :day, :date, null: false
      add :status, :string, null: false, default: "pending"
      add :ok_at, :utc_datetime_usec
      add :alerted_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:checkins, [:user_id, :day])

    create constraint(:checkins, :checkins_status_check,
             check: "status IN ('pending','ok','missed')"
           )

    # A trusted contact suggests a schedule; it applies only when the person accepts.
    create table(:checkin_suggestions) do
      add :from_user_id, references(:users, on_delete: :delete_all), null: false
      add :to_user_id, references(:users, on_delete: :delete_all), null: false
      add :window_start, :time, null: false
      add :deadline, :time, null: false
      add :days, {:array, :integer}, null: false, default: [1, 2, 3, 4, 5, 6, 7]
      add :status, :string, null: false, default: "pending"
      add :decided_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:checkin_suggestions, [:to_user_id, :status])

    create unique_index(:checkin_suggestions, [:from_user_id, :to_user_id],
             where: "status = 'pending'",
             name: :checkin_suggestions_one_pending_index
           )

    create constraint(:checkin_suggestions, :checkin_suggestions_status_check,
             check: "status IN ('pending','accepted','declined')"
           )

    # ---------------------------------------------------------------- safe trips
    create table(:trips) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :destination, :"geography(Point,4326)", null: false
      add :destination_label, :string, size: 120
      add :expected_arrival_at, :utc_datetime_usec, null: false
      add :share_with_contact_ids, {:array, :bigint}, null: false, default: []
      add :status, :string, null: false, default: "active"
      add :last_location, :"geography(Point,4326)"
      add :last_location_at, :utc_datetime_usec
      add :asked_at, :utc_datetime_usec
      add :alerted_at, :utc_datetime_usec
      add :ended_at, :utc_datetime_usec
      add :sos_event_id, references(:sos_events, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:trips, [:user_id],
             where: "status = 'active'",
             name: :trips_one_active_index
           )

    create index(:trips, [:expected_arrival_at], where: "status = 'active'")
    create index(:trips, [:ended_at], where: "status <> 'active'")

    create constraint(:trips, :trips_status_check,
             check: "status IN ('active','arrived','cancelled','sos')"
           )
  end
end
