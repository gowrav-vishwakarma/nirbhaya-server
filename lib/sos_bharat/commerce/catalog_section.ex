defmodule SosBharat.Commerce.CatalogSection do
  @moduledoc "A group of catalog items (\"Breads\", \"Cakes\")."
  use SosBharat.Schema

  schema "catalog_sections" do
    belongs_to :shop, SosBharat.Commerce.Shop
    field :name, :string
    field :position, :integer, default: 0
    timestamps()
  end

  def changeset(s, attrs) do
    s
    |> cast(attrs, [:name, :position])
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 60)
    |> validate_number(:position, greater_than_or_equal_to: 0, less_than: 10_000)
  end
end
