defmodule SosBharat.Repo.Migrations.RemoteSos do
  @moduledoc """
  Raise SOS for someone (docs/api.md §8): trusted-contact flags, the last known location, and
  who raised an SOS, from which location, the coordinator's notes and the outcome.
  """
  use Ecto.Migration

  def change do
    alter table(:emergency_contacts) do
      add :can_raise_sos, :boolean, null: false, default: false
      add :share_last_location, :boolean, null: false, default: false
    end

    # /me/trusted-by and the permission check: contact_user_id = me AND can_raise_sos.
    create index(:emergency_contacts, [:contact_user_id],
             where: "can_raise_sos",
             name: :emergency_contacts_trusted_index
           )

    alter table(:users) do
      add :last_location, :"geography(Point,4326)"
      add :last_location_at, :utc_datetime_usec
      add :last_location_accuracy_m, :float
    end

    create index(:users, [:last_location_at],
             where: "last_location IS NOT NULL",
             name: :users_last_location_purge_index
           )

    alter table(:sos_events) do
      add :raised_by_id, references(:users, on_delete: :nilify_all)
      add :location_source, :text, null: false, default: "device"
      add :notes, :map, null: false, default: fragment("'[]'::jsonb")
      add :outcome, :text
      add :outcome_text, :string, size: 500
    end

    # Rate limits (per raiser per 24 h) and the admin "remote" filter.
    create index(:sos_events, [:raised_by_id, :inserted_at], where: "raised_by_id IS NOT NULL")

    create constraint(:sos_events, :sos_events_location_source_check,
             check: "location_source IN ('device','home_place','last_known','map_pick')"
           )

    create constraint(:sos_events, :sos_events_outcome_check,
             check: "outcome IS NULL OR outcome IN ('helped','hospital','false_alarm','other')"
           )
  end
end
