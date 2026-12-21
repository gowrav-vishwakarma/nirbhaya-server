defmodule SosBharat.Care.Trip do
  @moduledoc "A safe trip (§9.5): destination + expected arrival, shared live with chosen contacts."
  use SosBharat.Schema
  import Ecto.Changeset

  @max_trip_s 24 * 3600

  schema "trips" do
    belongs_to :user, SosBharat.Accounts.User
    field :destination, Geo.PostGIS.Geometry
    field :destination_label, :string
    field :expected_arrival_at, :utc_datetime_usec
    field :share_with_contact_ids, {:array, :id}, default: []
    field :status, :string, default: "active"
    field :last_location, Geo.PostGIS.Geometry
    field :last_location_at, :utc_datetime_usec
    field :asked_at, :utc_datetime_usec
    field :alerted_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    belongs_to :sos_event, SosBharat.Safety.SosEvent
    timestamps()
  end

  def create_changeset(trip, attrs, now) do
    trip
    |> cast(attrs, [:destination_label, :expected_arrival_at, :share_with_contact_ids])
    |> validate_required([:destination, :expected_arrival_at])
    |> validate_length(:destination_label, max: 120)
    |> validate_change(:expected_arrival_at, fn _, at ->
      cond do
        DateTime.compare(at, now) != :gt -> [expected_arrival_at: "must be in the future"]
        DateTime.diff(at, now) > @max_trip_s -> [expected_arrival_at: "must be within 24 hours"]
        true -> []
      end
    end)
    |> validate_length(:share_with_contact_ids, min: 1, max: 10)
    |> unique_constraint(:user_id, name: :trips_one_active_index, message: "already on a trip")
  end
end
