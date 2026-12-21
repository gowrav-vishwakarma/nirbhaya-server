defmodule SosBharat.Admin.RefreshToken do
  @moduledoc "Rotating admin refresh token (HMAC stored), carried in an httpOnly cookie."
  use SosBharat.Schema

  schema "admin_refresh_tokens" do
    belongs_to :admin, SosBharat.Admin.AdminUser
    field :token_hash, :binary
    field :family_id, Ecto.UUID
    field :expires_at, :utc_datetime_usec
    field :revoked_at, :utc_datetime_usec
    field :replaced_by_id, :integer
    timestamps()
  end
end
