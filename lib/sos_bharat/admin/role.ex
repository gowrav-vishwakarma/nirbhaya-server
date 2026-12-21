defmodule SosBharat.Admin.Role do
  @moduledoc "An admin role: a named set of permission strings. `super_admin` has all."
  use SosBharat.Schema

  schema "admin_roles" do
    field :name, :string
    has_many :role_permissions, SosBharat.Admin.RolePermission
    timestamps()
  end

  def changeset(r, attrs) do
    r
    |> cast(attrs, [:name])
    |> validate_required([:name])
    |> validate_format(:name, ~r/^[a-z][a-z0-9_]{1,59}$/)
    |> unique_constraint(:name)
  end
end
