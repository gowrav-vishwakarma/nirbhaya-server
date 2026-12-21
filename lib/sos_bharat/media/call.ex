defmodule SosBharat.Media.Call do
  @moduledoc "A 1:1 call (P2P WebRTC, signalled over `call:<id>`)."
  use SosBharat.Schema

  schema "calls" do
    field :kind, :string, default: "p2p"
    belongs_to :sos_event, SosBharat.Safety.SosEvent
    belongs_to :caller, SosBharat.Accounts.User
    belongs_to :callee, SosBharat.Accounts.User
    field :room, :string
    field :video, :boolean, default: false
    field :status, :string, default: "ringing"
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    timestamps()
  end
end
