defmodule SosBharat.Commerce.ShopReview do
  @moduledoc "A buyer's rating of a completed order."
  use SosBharat.Schema

  schema "shop_reviews" do
    belongs_to :shop, SosBharat.Commerce.Shop
    belongs_to :order, SosBharat.Commerce.Order
    belongs_to :buyer, SosBharat.Accounts.User
    field :rating, :integer
    field :text, :string
    timestamps()
  end

  def changeset(r, attrs) do
    r
    |> cast(attrs, [:rating, :text])
    |> validate_required([:rating])
    |> validate_number(:rating, greater_than_or_equal_to: 1, less_than_or_equal_to: 5)
    |> validate_length(:text, max: 500)
    |> unique_constraint(:order_id, message: "already reviewed")
  end
end
