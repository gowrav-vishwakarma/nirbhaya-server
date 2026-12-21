defmodule SosBharat.Accounts.Accessory do
  @moduledoc "A paired SOS trigger device (BLE panic button, watch...). See architecture.md."
  use SosBharat.Schema

  schema "accessories" do
    belongs_to :user, SosBharat.Accounts.User
    field :kind, :string
    field :name, :string
    field :identifier, :string
    field :profile, :map, default: %{}
    field :last_seen_at, :utc_datetime_usec
    timestamps()
  end

  def changeset(accessory, attrs) do
    accessory
    |> cast(attrs, [:kind, :name, :identifier, :profile, :last_seen_at])
    |> validate_required([:kind, :name, :identifier])
    |> validate_inclusion(:kind, ~w(ble_button watch other))
    |> validate_length(:name, max: 100)
    |> validate_length(:identifier, max: 200)
    |> validate_change(:profile, fn :profile, p ->
      if byte_size(Jason.encode!(p)) > 8_000, do: [profile: "is too large"], else: []
    end)
    |> unique_constraint([:user_id, :identifier])
  end
end
