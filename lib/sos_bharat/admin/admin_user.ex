defmodule SosBharat.Admin.AdminUser do
  @moduledoc "An admin-panel account (email + bcrypt password, optional TOTP)."
  use SosBharat.Schema

  schema "admins" do
    field :email, :string
    field :password_hash, :string, redact: true
    field :password, :string, virtual: true, redact: true
    field :name, :string
    field :phone, :string
    belongs_to :role, SosBharat.Admin.Role
    field :status, :string, default: "active"
    field :last_login_at, :utc_datetime_usec
    field :totp_secret_enc, :binary, redact: true
    field :totp_enabled, :boolean, default: false
    field :failed_logins, :integer, default: 0
    field :locked_until, :utc_datetime_usec
    field :setup_token_hash, :binary, redact: true
    field :setup_expires_at, :utc_datetime_usec
    field :legacy_id, :integer
    # docs/moderation.md: `global`, or `area` = only what is inside their grants.
    field :scope, :string, default: "global"
    has_many :grants, SosBharat.Moderation.Grant, foreign_key: :admin_id
    timestamps()
  end

  def changeset(a, attrs) do
    a
    |> cast(attrs, [:email, :name, :phone, :role_id, :status, :scope])
    |> validate_required([:email, :name])
    |> validate_inclusion(:scope, ~w(global area))
    |> update_change(:email, &(&1 |> String.trim() |> String.downcase()))
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+$/)
    |> validate_length(:email, max: 160)
    |> validate_length(:name, min: 1, max: 120)
    |> validate_inclusion(:status, ~w(active disabled))
    |> unique_constraint(:email, name: :admins_email_index)
    |> foreign_key_constraint(:role_id)
  end

  def password_changeset(a, attrs) do
    a
    |> cast(attrs, [:password])
    |> validate_required([:password])
    |> validate_length(:password, min: 12, max: 128)
    |> then(fn cs ->
      case get_change(cs, :password) do
        nil ->
          cs

        pw ->
          cs |> put_change(:password_hash, Bcrypt.hash_pwd_salt(pw)) |> delete_change(:password)
      end
    end)
  end
end
