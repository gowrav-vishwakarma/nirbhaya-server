defmodule SosBharat.Moderation.Grant do
  @moduledoc """
  A moderator's range (docs/moderation.md §2): one LGD district, one state, or national. Staff
  grants (admin_id) are the admin's "areas" in the console; community grants (user_id) carry a
  `rank` whose template gives their rights (`SosBharat.Moderation`). Ranges are matched by plain equality on `district_code` / `state`, never by location.
  """
  use SosBharat.Schema
  import Ecto.Changeset

  alias SosBharat.Accounts.User
  alias SosBharat.Geo.Districts

  schema "moderator_grants" do
    belongs_to :admin, SosBharat.Admin.AdminUser
    belongs_to :user, SosBharat.Accounts.User
    field :level, :string
    # Community grants: the rights template (district_1 | district_2 | state | national).
    field :rank, :string
    field :rank_since, :utc_datetime_usec
    field :state, :string
    field :district_code, :integer
    field :label, :string, default: ""
    field :rights, {:array, :string}, default: []
    field :removed_rights, {:array, :string}, default: []
    field :source, :string, default: "appointed"
    field :status, :string, default: "active"
    field :suspended_until, :utc_datetime_usec
    field :reason, :string
    belongs_to :granted_by_admin, SosBharat.Admin.AdminUser
    timestamps()
  end

  @doc """
  A staff area from the console: `{kind: "district", state, district_code}` (or `city`, the
  district's name, instead of the code) or `{kind: "state", state}`.
  """
  def admin_area_changeset(%__MODULE__{} = g, %{} = attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    put_range(change(g), attrs["kind"], attrs)
  end

  def admin_area_changeset(g, _), do: g |> change() |> add_error(:areas, "must be objects")

  defp put_range(cs, kind, attrs) when kind in ["district", "city"] do
    state = User.canonical_state(attrs["state"])

    district =
      case attrs["district_code"] do
        code when is_integer(code) -> Districts.by_code(code)
        _ -> Districts.lookup(state, attrs["city"] && User.squish(to_string(attrs["city"])))
      end

    if district && district.state == state,
      do:
        change(cs,
          level: "district",
          state: state,
          district_code: district.code,
          label: "#{district.name}, #{state}"
        ),
      else: add_error(cs, :areas, "a district must be one of the chosen state's districts")
  end

  defp put_range(cs, "state", attrs) do
    case User.canonical_state(attrs["state"]) do
      nil -> add_error(cs, :areas, "unknown state")
      state -> change(cs, level: "state", state: state, label: state)
    end
  end

  defp put_range(cs, _, _), do: add_error(cs, :areas, "kind must be district or state")

  @doc "The console's view: `{id, kind, label, state, district_code, city}`."
  def to_area(%__MODULE__{} = g) do
    %{
      id: g.id,
      kind: g.level,
      label: g.label,
      state: g.state,
      district_code: g.district_code,
      city: with(%{name: n} <- Districts.by_code(g.district_code), do: n)
    }
  end
end
