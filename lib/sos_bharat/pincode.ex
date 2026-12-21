defmodule SosBharat.Pincode do
  @moduledoc "India Post pincode directory, used for the city/pincode search."
  use SosBharat.Schema
  import Ecto.Query
  alias SosBharat.Repo

  schema "pincodes" do
    field :pincode, :string
    field :office, :string
    field :district, :string
    field :state, :string
    field :geo, Geo.PostGIS.Geometry
  end

  @doc "Search by pincode prefix (digits) or district prefix. Distinct district/pincode pairs, max 50."
  def search(q) when is_binary(q) do
    q = String.trim(q)

    base =
      if String.match?(q, ~r/^\d{1,6}$/) do
        from p in __MODULE__, where: like(p.pincode, ^"#{q}%")
      else
        pattern = String.downcase(q) |> String.replace(~r/[%_\\]/, "") |> Kernel.<>("%")
        from p in __MODULE__, where: like(fragment("lower(?)", p.district), ^pattern)
      end

    from(p in base,
      distinct: [p.district, p.pincode],
      select: %{pincode: p.pincode, district: p.district, state: p.state, office: p.office},
      order_by: [p.district, p.pincode],
      limit: 50
    )
    |> Repo.all()
  end
end
