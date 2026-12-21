defmodule SosBharat.Safety.SosLocation do
  @moduledoc "One point of the live trail of an SOS."
  use SosBharat.Schema

  schema "sos_locations" do
    belongs_to :sos_event, SosBharat.Safety.SosEvent
    field :geo, Geo.PostGIS.Geometry
    field :accuracy_m, :float
    field :recorded_at, :utc_datetime_usec
    timestamps(updated_at: false)
  end
end
