defmodule SosBharat.Safety.SosAlert do
  @moduledoc "An SOS alert delivered to a contact or a nearby volunteer."
  use SosBharat.Schema

  schema "sos_alerts" do
    belongs_to :sos_event, SosBharat.Safety.SosEvent
    belongs_to :recipient, SosBharat.Accounts.User
    field :kind, :string
    field :status, :string, default: "sent"
    field :place_name, :string
    field :distance_m, :float
    field :seen_at, :utc_datetime_usec
    field :responded_at, :utc_datetime_usec
    timestamps()
  end
end
