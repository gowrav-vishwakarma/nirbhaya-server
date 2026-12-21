defmodule SosBharat.Safety.Responder do
  @moduledoc "Someone who accepted an SOS alert and is helping."
  use SosBharat.Schema

  schema "responders" do
    belongs_to :sos_event, SosBharat.Safety.SosEvent
    belongs_to :user, SosBharat.Accounts.User
    field :status, :string, default: "accepted"
    field :geo, Geo.PostGIS.Geometry
    field :eta_s, :integer
    field :accepted_at, :utc_datetime_usec
    field :arrived_at, :utc_datetime_usec
    field :done_at, :utc_datetime_usec
    timestamps()
  end
end
