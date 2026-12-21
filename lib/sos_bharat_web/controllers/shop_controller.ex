defmodule SosBharatWeb.ShopController do
  @moduledoc "Public shops: nearby search, shop page and cart quotes (docs/api.md §5)."
  use SosBharatWeb, :controller
  alias SosBharat.Commerce

  def nearby(conn, params) do
    with {:ok, cards, next} <- Commerce.nearby(params),
         do: json(conn, Views.page(cards, next, &Views.shop_card/1))
  end

  def show(conn, %{"id" => id}) do
    with {:ok, shop} <- Commerce.get_public_shop(id) do
      page = Commerce.shop_page(shop)

      json(conn, %{
        shop: Views.shop(shop),
        sections: Enum.map(page.sections, &Views.section/1),
        items: Enum.map(page.items, &Views.catalog_item/1),
        reviews: Enum.map(page.reviews, &Views.review/1)
      })
    end
  end

  def quote(conn, %{"id" => id} = params) do
    with {:ok, shop} <- Commerce.get_public_shop(id),
         {:ok, q} <- Commerce.quote_cart(shop, params) do
      json(
        conn,
        Map.take(q, [
          :subtotal_paise,
          :delivery_charge_paise,
          :total_paise,
          :distance_m,
          :problems,
          :fulfilment
        ])
      )
    end
  end
end
