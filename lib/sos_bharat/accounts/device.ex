defmodule SosBharat.Accounts.Device do
  @moduledoc "A phone/browser a user signed in on. Holds the push token for that device."
  use SosBharat.Schema

  schema "devices" do
    belongs_to :user, SosBharat.Accounts.User
    field :device_uid, :string
    field :platform, :string
    field :app_version, :string
    field :push_token, :string
    field :push_token_updated_at, :utc_datetime_usec
    field :last_seen_at, :utc_datetime_usec
    timestamps()
  end

  def changeset(device, attrs) do
    device
    |> cast(attrs, [:device_uid, :platform, :app_version, :push_token])
    |> validate_required([:device_uid, :platform])
    |> validate_length(:device_uid, min: 4, max: 128)
    |> validate_inclusion(:platform, ~w(android ios web))
    |> validate_length(:app_version, max: 32)
    |> validate_length(:push_token, max: 4096)
  end
end
