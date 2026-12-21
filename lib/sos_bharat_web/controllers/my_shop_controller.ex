defmodule SosBharatWeb.MyShopController do
  @moduledoc "My shop: profile, quick status toggles, catalog sections and items, stats."
  use SosBharatWeb, :controller
  alias SosBharat.Commerce

  # ---------------------------------------------------------------- shop
  def show(conn, _) do
    with {:ok, shop} <- my_shop(conn), do: json(conn, Views.shop(shop, true))
  end

  def upsert(conn, params) do
    with {:ok, shop, place} <- Commerce.upsert_shop(me(conn), params) do
      body = Views.shop(shop, true)
      json(conn, if(place, do: Map.put(body, :volunteer_place, place), else: body))
    end
  end

  def delete(conn, _) do
    with {:ok, shop} <- my_shop(conn),
         {:ok, _} <- Commerce.delete_shop(shop),
         do: no_content(conn)
  end

  def status(conn, params) do
    with {:ok, shop} <- my_shop(conn),
         {:ok, shop} <- Commerce.set_shop_status(shop, params),
         do: json(conn, Views.shop(shop, true))
  end

  def stats(conn, params) do
    with {:ok, shop} <- my_shop(conn),
         {:ok, stats} <- Commerce.stats(shop, params),
         do: json(conn, stats)
  end

  # ---------------------------------------------------------------- sections
  def sections(conn, _) do
    with {:ok, shop} <- my_shop(conn),
         do: json(conn, %{data: Enum.map(Commerce.list_sections(shop), &Views.section/1)})
  end

  def create_section(conn, params) do
    with {:ok, shop} <- my_shop(conn),
         {:ok, s} <- Commerce.create_section(shop, params),
         do: created(conn, Views.section(s))
  end

  def update_section(conn, %{"id" => id} = params) do
    with {:ok, shop, s} <- my_section(conn, id),
         :ok <- Policy.authorize(:manage_shop, me(conn), {shop, s}),
         {:ok, s} <- Commerce.update_section(s, params),
         do: json(conn, Views.section(s))
  end

  def delete_section(conn, %{"id" => id}) do
    with {:ok, _shop, s} <- my_section(conn, id),
         {:ok, _} <- Commerce.delete_section(s),
         do: no_content(conn)
  end

  def reorder_sections(conn, params) do
    with {:ok, shop} <- my_shop(conn),
         {:ok, rows} <- Commerce.reorder_sections(shop, params["ids"]),
         do: json(conn, %{data: Enum.map(rows, &Views.section/1)})
  end

  # ---------------------------------------------------------------- items
  def items(conn, _) do
    with {:ok, shop} <- my_shop(conn),
         do: json(conn, %{data: Enum.map(Commerce.list_items(shop), &Views.catalog_item/1)})
  end

  def create_item(conn, params) do
    with {:ok, shop} <- my_shop(conn),
         {:ok, i} <- Commerce.create_item(shop, me(conn), params),
         do: created(conn, Views.catalog_item(i))
  end

  def update_item(conn, %{"id" => id} = params) do
    with {:ok, shop, i} <- my_item(conn, id),
         {:ok, i} <- Commerce.update_item(i, shop, me(conn), params),
         do: json(conn, Views.catalog_item(i))
  end

  def delete_item(conn, %{"id" => id}) do
    with {:ok, _shop, i} <- my_item(conn, id),
         {:ok, _} <- Commerce.delete_item(i),
         do: no_content(conn)
  end

  def stock(conn, %{"id" => id} = params) do
    with {:ok, _shop, i} <- my_item(conn, id),
         {:ok, i} <- Commerce.set_stock(i, params["in_stock"]),
         do: json(conn, Views.catalog_item(i))
  end

  def reorder_items(conn, params) do
    with {:ok, shop} <- my_shop(conn),
         {:ok, rows} <- Commerce.reorder_items(shop, params["ids"]),
         do: json(conn, %{data: Enum.map(rows, &Views.catalog_item/1)})
  end

  # ---------------------------------------------------------------- helpers
  defp my_shop(conn) do
    case Commerce.my_shop(me(conn)) do
      nil -> {:error, {:not_found, "no_shop", "You haven't set up a shop yet."}}
      shop -> with :ok <- Policy.authorize(:manage_shop, me(conn), shop), do: {:ok, shop}
    end
  end

  # Another shop's section/item is reported as 404, never 403.
  defp my_section(conn, id) do
    with {:ok, shop} <- my_shop(conn),
         {:ok, s} <- load(Commerce.get_section(id), &mine(conn, shop, &1)),
         do: {:ok, shop, s}
  end

  defp my_item(conn, id) do
    with {:ok, shop} <- my_shop(conn),
         {:ok, i} <- load(Commerce.get_item(id), &mine(conn, shop, &1)),
         do: {:ok, shop, i}
  end

  defp mine(conn, shop, row) do
    case Policy.authorize(:manage_shop, me(conn), {shop, row}) do
      :ok -> :ok
      _ -> {:error, :not_found}
    end
  end
end
