defmodule SosBharat.Admin.RolePermission do
  @moduledoc false
  use SosBharat.Schema

  schema "admin_role_permissions" do
    belongs_to :role, SosBharat.Admin.Role
    field :permission, :string
    timestamps(updated_at: false)
  end
end
