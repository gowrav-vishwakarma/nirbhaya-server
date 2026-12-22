defmodule SosBharat.Repo.Migrations.CommunityModerators do
  @moduledoc """
  docs/moderation.md phase 3: community moderator ranks, nominations, the action log and the
  controls (mute, promotion block). Ranges stay plain district_code / state equality.
  """
  use Ecto.Migration

  def change do
    alter table(:moderator_grants) do
      # Rights template: district_1 | district_2 | state | national (null for staff areas).
      add :rank, :text
      add :rank_since, :utc_datetime_usec
    end

    create constraint(:moderator_grants, :moderator_grants_rank,
             check: "rank IS NULL OR rank IN ('district_1','district_2','state','national')"
           )

    # One community grant per user; staff may hold several areas.
    create unique_index(:moderator_grants, [:user_id],
             where: "user_id IS NOT NULL",
             name: :moderator_grants_one_community
           )

    create index(:moderator_grants, [:rank, :status], where: "user_id IS NOT NULL")

    alter table(:users) do
      # Set by a moderator's mute; kept after it ends so promotion can see recent mutes.
      add :muted_until, :utc_datetime_usec
      add :mod_promotion_blocked, :boolean, null: false, default: false
    end

    alter table(:post_reports) do
      add :resolved_by_user_id, references(:users, on_delete: :nilify_all)
      add :escalated_at, :utc_datetime_usec
      add :escalated_by_user_id, references(:users, on_delete: :nilify_all)
    end

    # A moderator holding the reported post for review.
    execute(
      """
      ALTER TABLE post_reports DROP CONSTRAINT post_reports_resolution_check,
        ADD CONSTRAINT post_reports_resolution_check
        CHECK (resolution IS NULL OR resolution IN ('dismiss','hide_post','block_user','hold_post'))
      """,
      """
      ALTER TABLE post_reports DROP CONSTRAINT post_reports_resolution_check,
        ADD CONSTRAINT post_reports_resolution_check
        CHECK (resolution IS NULL OR resolution IN ('dismiss','hide_post','block_user'))
      """
    )

    create table(:moderator_nominations) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :rank, :text, null: false
      add :state, :text
      add :district_code, :integer
      add :points, :integer, null: false, default: 0
      add :status, :text, null: false, default: "pending"
      add :note, :text
      add :decided_by_admin_id, references(:admins, on_delete: :nilify_all)
      add :decided_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:moderator_nominations, :moderator_nominations_rank,
             check: "rank IN ('district_2','state')"
           )

    create constraint(:moderator_nominations, :moderator_nominations_status,
             check: "status IN ('pending','approved','declined')"
           )

    create unique_index(:moderator_nominations, [:user_id],
             where: "status = 'pending'",
             name: :moderator_nominations_one_pending
           )

    create index(:moderator_nominations, [:status, :inserted_at])

    create table(:moderation_actions) do
      add :grant_id, references(:moderator_grants, on_delete: :nilify_all)
      add :user_id, references(:users, on_delete: :nilify_all)
      add :rank, :text
      # remove_comment | hold_post | dismiss_report | escalate_report | mute_user | flag_moderator
      add :action, :text, null: false
      add :target_type, :text, null: false
      add :target_id, :bigint, null: false
      add :state, :text
      add :district_code, :integer
      add :reason, :text
      add :meta, :map, null: false, default: %{}
      add :reversed_by_user_id, references(:users, on_delete: :nilify_all)
      add :reversed_by_admin_id, references(:admins, on_delete: :nilify_all)
      add :reversed_at, :utc_datetime_usec
      add :reverse_reason, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:moderation_actions, [:user_id, :inserted_at])
    create index(:moderation_actions, [:grant_id, :inserted_at])
    create index(:moderation_actions, [:district_code, :inserted_at])
    create index(:moderation_actions, [:state, :inserted_at])
    create index(:moderation_actions, [:target_type, :target_id])
  end
end
