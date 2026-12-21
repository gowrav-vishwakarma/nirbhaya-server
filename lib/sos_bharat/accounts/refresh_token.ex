defmodule SosBharat.Accounts.RefreshToken do
  @moduledoc "A rotating refresh token (stored as SHA-256). Tokens of one sign-in share a family."
  use SosBharat.Schema

  schema "refresh_tokens" do
    belongs_to :user, SosBharat.Accounts.User
    belongs_to :device, SosBharat.Accounts.Device
    field :token_hash, :binary
    field :family_id, Ecto.UUID
    field :expires_at, :utc_datetime_usec
    field :revoked_at, :utc_datetime_usec
    belongs_to :replaced_by, __MODULE__
    timestamps()
  end
end
