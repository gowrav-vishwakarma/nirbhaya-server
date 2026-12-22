defmodule SosBharat.Commerce.Order do
  @moduledoc "An order from a buyer to a shop, with a snapshot of the items and prices."
  use SosBharat.Schema

  @statuses ~w(placed accepted rejected preparing out_for_delivery ready_for_pickup delivered
               picked_up cancelled_by_buyer cancelled_by_shop)
  @final ~w(rejected delivered picked_up cancelled_by_buyer cancelled_by_shop)

  def statuses, do: @statuses
  def final_statuses, do: @final

  schema "orders" do
    field :number, :string
    belongs_to :buyer, SosBharat.Accounts.User
    belongs_to :shop, SosBharat.Commerce.Shop
    belongs_to :seller, SosBharat.Accounts.User
    has_one :review, SosBharat.Commerce.ShopReview
    field :shop_name, :string
    field :items, {:array, :map}, default: []
    field :fulfilment, :string, default: "delivery"
    field :delivery_address_text, :string
    field :delivery_geo, Geo.PostGIS.Geometry
    field :distance_m, :integer
    field :subtotal_paise, :integer
    field :delivery_charge_paise, :integer
    field :total_paise, :integer
    field :payment_method, :string, default: "cash"
    field :buyer_note, :string
    field :status, :string, default: "placed"
    field :status_history, {:array, :map}, default: []
    field :cancel_reason, :string
    field :idempotency_key, :string
    timestamps()
  end

  def open?(%__MODULE__{status: s}), do: s not in @final

  @doc "Was it accepted at some point (the shop may then see the buyer's phone and address)?"
  def accepted?(%__MODULE__{status_history: h}), do: Enum.any?(h, &(&1["status"] == "accepted"))
end
