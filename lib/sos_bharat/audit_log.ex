defmodule SosBharat.AuditLog do
  @moduledoc "Append-only audit trail for the SOS lifecycle and admin actions."
  use SosBharat.Schema
  alias SosBharat.Repo

  schema "audit_log" do
    field :actor_type, :string
    field :actor_id, :integer
    field :action, :string
    field :target_type, :string
    field :target_id, :integer
    field :meta, :map, default: %{}
    field :ip, :string
    timestamps(updated_at: false)
  end

  @doc "Records an entry. `actor` is `{:user, id}`, `{:admin, id}` or `:system`."
  def record(actor, action, target \\ nil, meta \\ %{}, ip \\ nil) do
    {actor_type, actor_id} =
      case actor do
        {type, id} -> {to_string(type), id}
        :system -> {"system", nil}
      end

    {target_type, target_id} =
      case target do
        {type, id} -> {to_string(type), id}
        nil -> {nil, nil}
      end

    Repo.insert!(%__MODULE__{
      actor_type: actor_type,
      actor_id: actor_id,
      action: action,
      target_type: target_type,
      target_id: target_id,
      meta: meta,
      ip: ip
    })
  end
end
