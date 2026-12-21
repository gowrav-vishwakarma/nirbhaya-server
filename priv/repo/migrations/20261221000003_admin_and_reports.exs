defmodule SosBharat.Repo.Migrations.AdminAndReports do
  @moduledoc "Admin sessions, TOTP, lockout, invites, and post reports (api.md §2.12)."
  use Ecto.Migration

  def change do
    alter table(:admins) do
      modify :password_hash, :text, null: true, from: {:text, null: false}
      add :totp_secret_enc, :binary
      add :totp_enabled, :boolean, null: false, default: false
      add :failed_logins, :integer, null: false, default: 0
      add :locked_until, :utc_datetime_usec
      add :setup_token_hash, :binary
      add :setup_expires_at, :utc_datetime_usec
    end

    create unique_index(:admins, [:setup_token_hash])

    create table(:admin_refresh_tokens) do
      add :admin_id, references(:admins, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false
      add :family_id, :uuid, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :revoked_at, :utc_datetime_usec
      add :replaced_by_id, references(:admin_refresh_tokens, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:admin_refresh_tokens, [:token_hash])
    create index(:admin_refresh_tokens, [:family_id])
    create index(:admin_refresh_tokens, [:admin_id])

    create table(:post_reports) do
      add :post_id, references(:posts, on_delete: :delete_all), null: false
      add :reporter_id, references(:users, on_delete: :delete_all), null: false
      add :reason, :string, size: 500, null: false
      add :status, :text, null: false, default: "open"
      add :resolution, :text
      add :resolved_by_id, references(:admins, on_delete: :nilify_all)
      add :resolved_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:post_reports, [:post_id, :reporter_id])
    create index(:post_reports, [:status, :id])

    create constraint(:post_reports, :post_reports_status_check,
             check: "status IN ('open','resolved')"
           )

    create constraint(:post_reports, :post_reports_resolution_check,
             check: "resolution IS NULL OR resolution IN ('dismiss','hide_post','block_user')"
           )

    alter table(:posts) do
      add :reports_count, :integer, null: false, default: 0
    end
  end
end
