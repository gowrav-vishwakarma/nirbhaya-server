defmodule SosBharat.Repo.Migrations.ModeratorGrants do
  @moduledoc """
  docs/moderation.md phase 2: scoped staff, with plain district/state ranges (no geo search).

  - `district_code` (LGD) on users (from their profile), posts (the author's when posted) and SOS
    events (the person's when raised, with `state`, filled by a trigger).
  - `admins.scope`: `global` (everything, as before) or `area` (only their grants' districts/states).
  - `moderator_grants`: a holder's ranges. Staff (admin_id) now; community moderators (user_id) in
    phase 3. Level `district` (one LGD district), `state`, or `national`.
  """
  use Ecto.Migration

  def up do
    for t <- [:users, :posts] do
      alter table(t), do: add(:district_code, :integer)
    end

    alter table(:sos_events) do
      add :state, :string, size: 60
      add :district_code, :integer
    end

    # Users: the district of their (already canonical) state and city.
    districts =
      SosBharat.Geo.Districts.all()
      |> Enum.map_join(",", fn d ->
        "(#{d.code}, '#{sql(d.state)}', '#{sql(String.downcase(d.name))}')"
      end)

    execute("""
    UPDATE users u SET district_code = d.code
    FROM (VALUES #{districts}) AS d(code, state, name)
    WHERE u.state = d.state AND lower(u.city) = d.name
    """)

    execute("""
    UPDATE posts p SET district_code = u.district_code
    FROM users u WHERE u.id = p.user_id AND p.district_code IS NULL
    """)

    execute("""
    UPDATE sos_events e SET state = u.state, district_code = u.district_code
    FROM users u WHERE u.id = e.user_id
    """)

    execute("""
    CREATE FUNCTION sos_events_place() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF NEW.state IS NULL THEN
        SELECT u.state, u.district_code INTO NEW.state, NEW.district_code
        FROM users u WHERE u.id = NEW.user_id;
      END IF;
      RETURN NEW;
    END $$
    """)

    execute("""
    CREATE TRIGGER sos_events_place BEFORE INSERT ON sos_events
    FOR EACH ROW EXECUTE FUNCTION sos_events_place()
    """)

    for t <- [:users, :posts, :sos_events] do
      create index(t, [:district_code])
      create index(t, [:state])
    end

    alter table(:admins) do
      add :scope, :text, null: false, default: "global"
    end

    create constraint(:admins, :admins_scope_check, check: "scope IN ('global','area')")

    create table(:moderator_grants) do
      add :admin_id, references(:admins, on_delete: :delete_all)
      add :user_id, references(:users, on_delete: :delete_all)
      add :level, :text, null: false
      add :state, :string, size: 60
      add :district_code, :integer
      add :label, :string, size: 100, null: false, default: ""
      add :rights, {:array, :text}, null: false, default: []
      add :removed_rights, {:array, :text}, null: false, default: []
      add :source, :text, null: false, default: "appointed"
      add :status, :text, null: false, default: "active"
      add :suspended_until, :utc_datetime_usec
      add :reason, :text
      add :granted_by_admin_id, references(:admins, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:moderator_grants, [:admin_id])
    create index(:moderator_grants, [:user_id])

    for {name, check} <- [
          holder: "(admin_id IS NULL) <> (user_id IS NULL)",
          level: "level IN ('district','state','national')",
          source: "source IN ('points','appointed')",
          status: "status IN ('active','suspended','revoked')",
          range: """
          (level = 'district' AND state IS NOT NULL AND district_code IS NOT NULL)
          OR (level = 'state' AND state IS NOT NULL)
          OR level = 'national'
          """
        ] do
      create constraint(:moderator_grants, :"moderator_grants_#{name}_check", check: check)
    end
  end

  def down do
    drop table(:moderator_grants)
    alter table(:admins), do: remove(:scope)
    execute("DROP TRIGGER sos_events_place ON sos_events")
    execute("DROP FUNCTION sos_events_place()")

    alter table(:sos_events) do
      remove :state
      remove :district_code
    end

    for t <- [:users, :posts], do: alter(table(t), do: remove(:district_code))
  end

  defp sql(s), do: String.replace(s, "'", "''")
end
