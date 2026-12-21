defmodule SosBharat.Commerce.CatalogItem do
  @moduledoc "A product of a shop. `price_paise` nil means price on request."
  use SosBharat.Schema

  schema "catalog_items" do
    belongs_to :shop, SosBharat.Commerce.Shop
    belongs_to :section, SosBharat.Commerce.CatalogSection
    field :title, :string
    field :description, :string
    field :image_keys, {:array, :string}, default: []
    field :price_paise, :integer
    field :mrp_paise, :integer
    field :unit_label, :string
    field :in_stock, :boolean, default: true
    field :max_per_order, :integer
    field :position, :integer, default: 0
    field :status, :string, default: "active"
    timestamps()
  end

  def changeset(i, attrs) do
    i
    |> cast(attrs, [
      :title,
      :description,
      :price_paise,
      :mrp_paise,
      :unit_label,
      :in_stock,
      :max_per_order,
      :position,
      :status
    ])
    |> validate_required([:title])
    |> validate_length(:title, min: 1, max: 120)
    |> validate_length(:description, max: 1000)
    |> validate_length(:unit_label, max: 40)
    |> validate_number(:price_paise,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 10_000_000
    )
    |> validate_number(:mrp_paise, greater_than_or_equal_to: 0, less_than_or_equal_to: 10_000_000)
    |> validate_number(:max_per_order, greater_than_or_equal_to: 1, less_than_or_equal_to: 999)
    |> validate_number(:position, greater_than_or_equal_to: 0, less_than: 10_000)
    |> validate_inclusion(:status, ~w(active hidden))
    |> validate_mrp()
  end

  defp validate_mrp(cs) do
    price = get_field(cs, :price_paise)
    mrp = get_field(cs, :mrp_paise)

    if is_integer(price) and is_integer(mrp) and mrp < price,
      do: add_error(cs, :mrp_paise, "must not be below the price"),
      else: cs
  end

  def available?(%__MODULE__{status: "active", in_stock: true}), do: true
  def available?(_), do: false
end
