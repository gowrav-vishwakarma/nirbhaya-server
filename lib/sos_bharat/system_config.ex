defmodule SosBharat.SystemConfig do
  @moduledoc "Key/value runtime settings editable by admins (`system_config` table)."
  use SosBharat.Schema

  @primary_key {:key, :string, autogenerate: false}
  schema "system_config" do
    field :value, SosBharat.JsonValue
    timestamps()
  end

  def changeset(config, attrs) do
    config
    |> cast(attrs, [:key, :value])
    |> validate_required([:key])
    |> validate_length(:key, max: 100)
  end
end
