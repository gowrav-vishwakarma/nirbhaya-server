defmodule SosBharatWeb.Admin.CommerceController do
  @moduledoc "Admin: shops (list, view, moderate) and orders (read-only)."
  use SosBharatWeb, :controller
  alias SosBharat.Commerce

  defp permit(conn, perm), do: Policy.authorize(:admin, admin(conn), perm)

  # A scoped admin gets 404 outside their districts/states (docs/moderation.md).
  defp in_scope(conn, resource, id) do
    if SosBharat.Moderation.Scope.visible?(admin(conn), resource, int_id(id)),
      do: :ok,
      else: {:error, :not_found}
  end

  def shops(conn, params) do
    with :ok <- permit(conn, "shops.read"),
         {:ok, rows, next} <- Commerce.admin_list_shops(params, admin(conn)),
         do: json(conn, Views.page(rows, next, &admin_shop/1))
  end

  def shop(conn, %{"id" => id}) do
    with :ok <- permit(conn, "shops.read"),
         :ok <- in_scope(conn, :shops, id),
         {:ok, shop} <- load(Commerce.admin_get_shop(id), fn _ -> :ok end) do
      page = Commerce.shop_page(shop)

      json(conn, %{
        shop: admin_shop(shop),
        sections: Enum.map(page.sections, &Views.section/1),
        items: Enum.map(Commerce.list_items(shop), &Views.catalog_item/1),
        reviews: Enum.map(page.reviews, &Views.review/1)
      })
    end
  end

  def moderate_shop(conn, %{"id" => id} = params) do
    with :ok <- permit(conn, "shops.moderate"),
         :ok <- in_scope(conn, :shops, id),
         {:ok, shop} <- load(Commerce.admin_get_shop(id), fn _ -> :ok end),
         {:ok, shop} <- Commerce.admin_moderate_shop(admin(conn), shop, params),
         do: json(conn, admin_shop(shop))
  end

  def orders(conn, params) do
    with :ok <- permit(conn, "shops.read"),
         {:ok, rows, next} <- Commerce.admin_list_orders(params, admin(conn)) do
      conn
      |> audit_phone_view("orders.index", Enum.map(rows, & &1.buyer_id))
      |> json(Views.page(rows, next, &Views.order(&1, :admin)))
    end
  end

  def order(conn, %{"id" => id}) do
    with :ok <- permit(conn, "shops.read"),
         :ok <- in_scope(conn, :orders, id),
         {:ok, order} <- Commerce.get_order(id) do
      conn |> audit_phone_view("orders.show", order.buyer_id) |> json(Views.order(order, :admin))
    end
  end

  defp admin_shop(shop) do
    shop
    |> Views.shop(true)
    |> Map.put(
      :owner,
      if(Ecto.assoc_loaded?(shop.user) and shop.user, do: Views.user_summary(shop.user))
    )
  end
end
