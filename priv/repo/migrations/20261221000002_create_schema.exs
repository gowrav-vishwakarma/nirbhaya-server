defmodule SosBharat.Repo.Migrations.CreateSchema do
  @moduledoc """
  The whole v3 data model (docs/api.md §1). Enums are `text` + check constraints so new values
  only need a constraint change. Points are `geography(Point,4326)` with GiST indexes.
  """
  use Ecto.Migration

  @geo :"geography(Point,4326)"

  defp enum(table, column, values) do
    list = Enum.map_join(values, ",", &"'#{&1}'")
    create constraint(table, :"#{table}_#{column}_check", check: "#{column} IN (#{list})")
  end

  defp gist(table, column \\ :geo), do: create(index(table, [column], using: :gist))

  def change do
    # ---------------------------------------------------------------- accounts
    create table(:users) do
      add :phone, :text, null: false
      add :name, :string, size: 100
      add :email, :string, size: 160
      add :avatar_key, :text
      add :age_group, :text
      add :dob, :date
      add :profession, :text
      add :city, :string, size: 100
      add :state, :string, size: 100
      add :pincode, :string, size: 6
      add :locale, :text, null: false, default: "en"
      add :default_app, :text, null: false, default: "sos"
      add :role, :text, null: false, default: "user"
      add :status, :text, null: false, default: "active"
      add :is_volunteer, :boolean, null: false, default: true
      add :auto_notify_nearby, :boolean, null: false, default: true
      add :sos_share_video, :boolean, null: false, default: true
      add :sos_record, :boolean, null: false, default: false
      add :sos_silent_default, :boolean, null: false, default: false
      add :available_for_paid_service, :boolean, null: false, default: false
      add :referral_code, :text
      add :referred_by_id, references(:users, on_delete: :nilify_all)
      add :is_ambassador, :boolean, null: false, default: false
      add :ambassador_since, :utc_datetime_usec
      add :socials, :map, null: false, default: %{}
      add :daily_post_limit, :integer, null: false, default: 10
      add :daily_like_limit, :integer, null: false, default: 100
      add :daily_comment_limit, :integer, null: false, default: 100
      add :points, :integer, null: false, default: 0
      add :business, :map
      add :verified_at, :utc_datetime_usec
      add :last_seen_at, :utc_datetime_usec
      add :deletion_reason, :text
      add :deletion_requested_at, :utc_datetime_usec
      add :delete_after, :utc_datetime_usec
      add :legacy_id, :integer
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:users, [:phone])
    create unique_index(:users, [:referral_code])
    create unique_index(:users, [:legacy_id])
    create index(:users, [:referred_by_id])
    create index(:users, [:city])
    create index(:users, [:state])
    create index(:users, [:delete_after], where: "status = 'delete_requested'")

    enum(:users, :age_group, ~w(under_13 girl_13_18 boy_13_18 woman_18_35 man_18_35 woman_35_plus
      man_35_plus senior_woman_60_plus senior_man_60_plus))

    enum(:users, :locale, ~w(en hi gu))
    enum(:users, :default_app, ~w(sos news community))
    enum(:users, :role, ~w(user volunteer ambassador adviser))
    enum(:users, :status, ~w(active blocked delete_requested))

    create table(:otp_challenges) do
      add :phone, :text, null: false
      add :code_hash, :binary, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :attempts, :integer, null: false, default: 0
      add :consumed_at, :utc_datetime_usec
      add :ip, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:otp_challenges, [:phone, :inserted_at])

    create table(:devices) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :device_uid, :string, size: 128, null: false
      add :platform, :text, null: false
      add :app_version, :string, size: 32
      add :push_token, :text
      add :push_token_updated_at, :utc_datetime_usec
      add :last_seen_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:devices, [:user_id, :device_uid])
    create index(:devices, [:push_token])
    create index(:devices, [:device_uid])
    enum(:devices, :platform, ~w(android ios web))

    create table(:refresh_tokens) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :device_id, references(:devices, on_delete: :delete_all)
      add :token_hash, :binary, null: false
      add :family_id, :uuid, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :revoked_at, :utc_datetime_usec
      add :replaced_by_id, references(:refresh_tokens, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:refresh_tokens, [:token_hash])
    create index(:refresh_tokens, [:family_id])
    create index(:refresh_tokens, [:user_id])
    create index(:refresh_tokens, [:device_id])

    create table(:accessories) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :kind, :text, null: false
      add :name, :string, size: 100, null: false
      add :identifier, :string, size: 200, null: false
      add :profile, :map, null: false, default: %{}
      add :last_seen_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:accessories, [:user_id, :identifier])
    enum(:accessories, :kind, ~w(ble_button watch other))

    # ---------------------------------------------------------------- safety
    create table(:emergency_contacts) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :contact_user_id, references(:users, on_delete: :nilify_all)
      add :name, :string, size: 100, null: false
      add :phone, :text, null: false
      add :relationship, :string, size: 50
      add :priority, :integer, null: false, default: 0
      add :status, :text, null: false, default: "pending"
      add :is_primary, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:emergency_contacts, [:user_id, :phone])
    create index(:emergency_contacts, [:contact_user_id])
    create index(:emergency_contacts, [:phone], where: "contact_user_id IS NULL")
    enum(:emergency_contacts, :status, ~w(pending accepted declined))

    create table(:places) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, size: 100, null: false
      add :geo, @geo, null: false
      add :kind, :text, null: false, default: "volunteer"
      timestamps(type: :utc_datetime_usec)
    end

    create index(:places, [:user_id])
    gist(:places)

    create unique_index(:places, [:user_id],
             where: "kind = 'business'",
             name: :places_one_business
           )

    enum(:places, :kind, ~w(volunteer business))

    create table(:sos_events) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :status, :text, null: false, default: "countdown"
      add :threat, :text, null: false, default: "unspecified"
      add :geo, @geo
      add :accuracy_m, :float
      add :last_location_at, :utc_datetime_usec
      add :contacts_only, :boolean, null: false, default: true
      add :silent, :boolean, null: false, default: false
      add :escalation_level, :integer, null: false, default: 0
      add :alert_at, :utc_datetime_usec
      add :escalate_at, :utc_datetime_usec
      add :informed_count, :integer, null: false, default: 0
      add :accepted_count, :integer, null: false, default: 0
      add :trigger_source, :text, null: false, default: "app_button"
      add :trigger_device_id, references(:accessories, on_delete: :nilify_all)
      add :media_room, :text
      add :recording_key, :text
      add :egress_id, :text
      add :idempotency_key, :string, size: 128
      add :resolved_at, :utc_datetime_usec
      add :cancelled_at, :utc_datetime_usec
      add :note, :string, size: 1000
      add :legacy_id, :integer
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:sos_events, [:user_id, :idempotency_key])
    create index(:sos_events, [:user_id, :id])

    create index(:sos_events, [:status, :inserted_at],
             where: "status IN ('countdown','active')",
             name: :sos_events_open
           )

    gist(:sos_events)
    enum(:sos_events, :status, ~w(countdown active resolved cancelled))
    enum(:sos_events, :threat, ~w(unspecified medical safety fire accident other))

    enum(:sos_events, :trigger_source, ~w(app_button ble_button widget volume_keys shake
      notification other))

    create constraint(:sos_events, :sos_events_escalation_level_check,
             check: "escalation_level BETWEEN 0 AND 3"
           )

    create table(:sos_locations) do
      add :sos_event_id, references(:sos_events, on_delete: :delete_all), null: false
      add :geo, @geo, null: false
      add :accuracy_m, :float
      add :recorded_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:sos_locations, [:sos_event_id, :recorded_at])

    create table(:sos_alerts) do
      add :sos_event_id, references(:sos_events, on_delete: :delete_all), null: false
      add :recipient_id, references(:users, on_delete: :delete_all), null: false
      add :kind, :text, null: false
      add :status, :text, null: false, default: "sent"
      add :place_name, :string, size: 255
      add :distance_m, :float
      add :seen_at, :utc_datetime_usec
      add :responded_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:sos_alerts, [:sos_event_id, :recipient_id])
    create index(:sos_alerts, [:recipient_id, :status])
    enum(:sos_alerts, :kind, ~w(contact volunteer))
    enum(:sos_alerts, :status, ~w(sent seen accepted declined discarded))

    create table(:responders) do
      add :sos_event_id, references(:sos_events, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :status, :text, null: false, default: "accepted"
      add :geo, @geo
      add :eta_s, :integer
      add :accepted_at, :utc_datetime_usec, null: false
      add :arrived_at, :utc_datetime_usec
      add :done_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:responders, [:sos_event_id, :user_id])
    create index(:responders, [:user_id])
    enum(:responders, :status, ~w(accepted en_route arrived done))

    create table(:sos_feedback) do
      add :sos_event_id, references(:sos_events, on_delete: :delete_all), null: false
      add :giver_id, references(:users, on_delete: :delete_all), null: false
      add :receiver_id, references(:users, on_delete: :delete_all), null: false
      add :rating, :integer, null: false
      add :text, :string, size: 1000
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:sos_feedback, [:sos_event_id, :receiver_id])
    create index(:sos_feedback, [:receiver_id])
    create constraint(:sos_feedback, :sos_feedback_rating_check, check: "rating BETWEEN 1 AND 5")

    # ---------------------------------------------------------------- media
    create table(:calls) do
      add :kind, :text, null: false, default: "p2p"
      add :sos_event_id, references(:sos_events, on_delete: :nilify_all)
      add :caller_id, references(:users, on_delete: :delete_all), null: false
      add :callee_id, references(:users, on_delete: :delete_all)
      add :room, :text
      add :video, :boolean, null: false, default: false
      add :status, :text, null: false, default: "ringing"
      add :started_at, :utc_datetime_usec
      add :ended_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:calls, [:caller_id])
    create index(:calls, [:callee_id])
    enum(:calls, :kind, ~w(p2p sfu))
    enum(:calls, :status, ~w(ringing active ended missed declined))

    create table(:uploads) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :key, :text, null: false
      add :purpose, :text, null: false
      add :content_type, :string, size: 100, null: false
      add :size, :bigint, null: false
      add :status, :text, null: false, default: "pending"
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:uploads, [:key])
    create index(:uploads, [:user_id])
    enum(:uploads, :purpose, ~w(avatar post catalog sos_recording news))
    enum(:uploads, :status, ~w(pending complete))

    # ---------------------------------------------------------------- community
    create table(:posts) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :kind, :text, null: false, default: "post"
      add :title, :string, size: 200, null: false, default: ""
      add :body, :text, null: false, default: ""
      add :media_keys, {:array, :text}, null: false, default: []
      add :video_url, :string, size: 500
      add :geo, @geo
      add :show_location, :boolean, null: false, default: true
      add :tags, {:array, :text}, null: false, default: []
      add :business_category, :text
      add :whatsapp, :string, size: 20
      add :priority, :text, null: false, default: "low"
      add :likes_count, :integer, null: false, default: 0
      add :comments_count, :integer, null: false, default: 0
      add :shares_count, :integer, null: false, default: 0
      add :status, :text, null: false, default: "active"
      add :deleted_at, :utc_datetime_usec
      add :search, :tsvector
      add :legacy_id, :integer
      timestamps(type: :utc_datetime_usec)
    end

    create index(:posts, [:user_id, :id])
    create index(:posts, [:status, :inserted_at])
    create index(:posts, [:search], using: :gin)
    create index(:posts, [:business_category], where: "business_category IS NOT NULL")
    gist(:posts)
    enum(:posts, :kind, ~w(post business testimonial))
    enum(:posts, :priority, ~w(low medium high))
    enum(:posts, :status, ~w(active hidden deleted))

    create constraint(:posts, :posts_media_keys_max,
             check: "coalesce(array_length(media_keys, 1), 0) <= 4"
           )

    execute(
      """
      CREATE FUNCTION posts_search_update() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        NEW.search :=
          setweight(to_tsvector('simple', coalesce(NEW.title, '')), 'A') ||
          setweight(to_tsvector('simple', coalesce(array_to_string(NEW.tags, ' '), '')), 'B') ||
          setweight(to_tsvector('simple', coalesce(NEW.body, '')), 'C');
        RETURN NEW;
      END $$;
      """,
      "DROP FUNCTION posts_search_update()"
    )

    execute(
      """
      CREATE TRIGGER posts_search_trigger BEFORE INSERT OR UPDATE OF title, body, tags
      ON posts FOR EACH ROW EXECUTE FUNCTION posts_search_update();
      """,
      "DROP TRIGGER posts_search_trigger ON posts"
    )

    create table(:post_likes, primary_key: false) do
      add :post_id, references(:posts, on_delete: :delete_all), primary_key: true
      add :user_id, references(:users, on_delete: :delete_all), primary_key: true
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:post_likes, [:user_id])

    create table(:comments) do
      add :post_id, references(:posts, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :parent_id, references(:comments, on_delete: :delete_all)
      add :body, :string, size: 1000, null: false
      add :likes_count, :integer, null: false, default: 0
      add :replies_count, :integer, null: false, default: 0
      add :status, :text, null: false, default: "active"
      timestamps(type: :utc_datetime_usec)
    end

    create index(:comments, [:post_id, :parent_id, :id])
    create index(:comments, [:user_id])
    enum(:comments, :status, ~w(active hidden deleted))

    create table(:comment_likes, primary_key: false) do
      add :comment_id, references(:comments, on_delete: :delete_all), primary_key: true
      add :user_id, references(:users, on_delete: :delete_all), primary_key: true
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create table(:daily_usage, primary_key: false) do
      add :user_id, references(:users, on_delete: :delete_all), primary_key: true
      add :day, :date, primary_key: true
      add :posts, :integer, null: false, default: 0
      add :likes, :integer, null: false, default: 0
      add :comments, :integer, null: false, default: 0
    end

    create table(:catalog_items) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :title, :string, size: 200, null: false
      add :image_key, :text
      add :price_text, :string, size: 50
      add :position, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create index(:catalog_items, [:user_id, :position])

    create table(:orders) do
      add :buyer_id, references(:users, on_delete: :delete_all), null: false
      add :seller_id, references(:users, on_delete: :delete_all), null: false
      add :items, :jsonb, null: false, default: fragment("'[]'::jsonb")
      add :status, :text, null: false, default: "pending"
      timestamps(type: :utc_datetime_usec)
    end

    create index(:orders, [:buyer_id, :id])
    create index(:orders, [:seller_id, :id])

    enum(:orders, :status, ~w(pending accepted cancelled_by_buyer cancelled_by_seller
      delivered))

    # ---------------------------------------------------------------- news
    create table(:news) do
      add :source, :text, null: false, default: "admin"
      add :source_url, :text
      add :title, :string, size: 300, null: false
      add :body, :text, null: false, default: ""
      add :image_url, :text
      add :categories, {:array, :text}, null: false, default: []
      add :is_indian, :boolean, null: false, default: true
      add :is_emergency, :boolean, null: false, default: false
      add :language, :string, size: 5, null: false, default: "en"
      add :status, :text, null: false, default: "active"
      add :published_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:news, [:source_url], where: "source_url IS NOT NULL")
    create index(:news, [:status, :published_at])
    create index(:news, [:categories], using: :gin)
    create index(:news, ["lower(title)"], name: :news_lower_title_index)
    enum(:news, :source, ~w(admin mediastack rss))
    enum(:news, :status, ~w(active archived))

    create table(:news_translations) do
      add :news_id, references(:news, on_delete: :delete_all), null: false
      add :language, :string, size: 5, null: false
      add :title, :string, size: 300, null: false
      add :body, :text, null: false, default: ""
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:news_translations, [:news_id, :language])

    # ---------------------------------------------------------------- rewards, admin, misc
    create table(:point_rules) do
      add :action, :text, null: false
      add :points, :integer, null: false, default: 0
      add :frequency, :text, null: false, default: "once"
      add :active, :boolean, null: false, default: true
      add :conditions, :map, null: false, default: %{}
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:point_rules, [:action])
    enum(:point_rules, :frequency, ~w(once daily weekly monthly always))

    create table(:point_events) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :action, :text, null: false
      add :points, :integer, null: false
      add :ref_type, :text
      add :ref_id, :bigint
      add :day, :date, null: false
      add :period, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:point_events, [:user_id, :id])

    create unique_index(:point_events, [:user_id, :action, :period],
             where: "period IS NOT NULL",
             name: :point_events_frequency_index
           )

    create table(:referrals) do
      add :referrer_id, references(:users, on_delete: :delete_all), null: false
      add :referred_id, references(:users, on_delete: :delete_all), null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:referrals, [:referred_id])
    create index(:referrals, [:referrer_id])

    create constraint(:referrals, :referrals_not_self, check: "referrer_id <> referred_id")

    create table(:activity_days, primary_key: false) do
      add :user_id, references(:users, on_delete: :delete_all), primary_key: true
      add :day, :date, primary_key: true
    end

    create index(:activity_days, [:day])

    create table(:suggestions) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :topic, :text, null: false
      add :body, :string, size: 2000, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create index(:suggestions, [:user_id])

    enum(:suggestions, :topic, ~w(app_feature safety_tip community_improvement other))

    create table(:system_config, primary_key: false) do
      add :key, :text, primary_key: true
      add :value, :map
      timestamps(type: :utc_datetime_usec)
    end

    create table(:admin_roles) do
      add :name, :string, size: 60, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:admin_roles, [:name])

    create table(:admin_role_permissions) do
      add :role_id, references(:admin_roles, on_delete: :delete_all), null: false
      add :permission, :string, size: 60, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:admin_role_permissions, [:role_id, :permission])

    create table(:admins) do
      add :email, :string, size: 160, null: false
      add :password_hash, :text, null: false
      add :name, :string, size: 120, null: false
      add :phone, :text
      add :role_id, references(:admin_roles, on_delete: :nilify_all)
      add :status, :text, null: false, default: "active"
      add :last_login_at, :utc_datetime_usec
      add :legacy_id, :integer
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:admins, ["lower(email)"], name: :admins_email_index)
    enum(:admins, :status, ~w(active disabled))

    create table(:audit_log) do
      add :actor_type, :text, null: false
      add :actor_id, :bigint
      add :action, :text, null: false
      add :target_type, :text
      add :target_id, :bigint
      add :meta, :map, null: false, default: %{}
      add :ip, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:audit_log, [:target_type, :target_id])
    create index(:audit_log, [:inserted_at])
    enum(:audit_log, :actor_type, ~w(user admin system))

    create table(:pincodes) do
      add :pincode, :string, size: 6, null: false
      add :office, :text
      add :district, :text
      add :state, :text
      add :geo, @geo
    end

    create index(:pincodes, [:pincode])

    create index(:pincodes, ["lower(district) text_pattern_ops"],
             name: :pincodes_district_prefix_index
           )
  end
end
