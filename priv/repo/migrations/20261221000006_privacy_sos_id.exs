defmodule SosBharat.Repo.Migrations.PrivacySosId do
  @moduledoc """
  Privacy (docs/api.md §6): `users.referral_code` becomes the public `sos_id` (normalised:
  upper case, letters and digits), new privacy settings, how a contact was added, and the
  `vouches` table (endpoints in v3.1).
  """
  use Ecto.Migration

  def up do
    rename table(:users), :referral_code, to: :sos_id
    execute("DROP INDEX IF EXISTS users_referral_code_index")
    execute("UPDATE users SET sos_id = upper(regexp_replace(sos_id, '[^a-zA-Z0-9]', '', 'g'))")
    execute("UPDATE users SET sos_id = NULL WHERE sos_id = ''")

    alter table(:users) do
      add :sos_id_rotated_at, :utc_datetime_usec
      add :show_full_name, :boolean, null: false, default: false
      add :share_phone_with_contacts, :boolean, null: false, default: false
    end

    create unique_index(:users, [:sos_id])
    create constraint(:users, :users_sos_id_format, check: "sos_id ~ '^[A-Z0-9]{4,16}$'")

    alter table(:emergency_contacts) do
      add :added_via, :text, null: false, default: "phone"
    end

    create constraint(:emergency_contacts, :emergency_contacts_added_via_check,
             check: "added_via IN ('phone','sos_id')"
           )

    create table(:vouches) do
      add :voucher_id, references(:users, on_delete: :delete_all), null: false
      add :vouchee_id, references(:users, on_delete: :delete_all), null: false
      add :method, :text, null: false
      add :cell, :text
      add :revoked_at, :utc_datetime_usec
      add :inserted_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create unique_index(:vouches, [:voucher_id, :vouchee_id])
    create index(:vouches, [:vouchee_id])
    create index(:vouches, [:voucher_id, :inserted_at])
    create constraint(:vouches, :vouches_method_check, check: "method IN ('code','qr_in_person')")
    create constraint(:vouches, :vouches_not_self, check: "voucher_id <> vouchee_id")
  end

  def down do
    drop table(:vouches)

    alter table(:emergency_contacts) do
      remove :added_via
    end

    drop constraint(:users, :users_sos_id_format)
    drop index(:users, [:sos_id])

    alter table(:users) do
      remove :sos_id_rotated_at
      remove :show_full_name
      remove :share_phone_with_contacts
    end

    rename table(:users), :sos_id, to: :referral_code
    create unique_index(:users, [:referral_code])
  end
end
