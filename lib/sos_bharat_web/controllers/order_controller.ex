defmodule SosBharatWeb.OrderController do
  @moduledoc "Orders: place (idempotent), list, view, status changes and reviews (docs/api.md §5)."
  use SosBharatWeb, :controller
  alias SosBharat.Commerce

  def create(conn, params) do
    with {:ok, key} <- idempotency_key(conn),
         {:ok, order, mode} <- Commerce.create_order(me(conn), params, key),
         {:ok, order} <- Commerce.get_order(order.id) do
      conn
      |> put_resp_header("idempotent-replayed", to_string(mode == :replayed))
      |> put_status(if(mode == :replayed, do: 200, else: 201))
      |> json(%{
        order: Views.order(order, :buyer),
        upi_link: Commerce.upi_link(order, order.shop)
      })
    end
  end

  def index(conn, params) do
    viewer = if params["role"] == "shop", do: :shop, else: :buyer

    with {:ok, rows, next} <- Commerce.list_orders(me(conn), params),
         do: json(conn, Views.page(rows, next, &Views.order(&1, viewer)))
  end

  def show(conn, %{"id" => id}) do
    with {:ok, order} <- my_order(conn, id),
         do: json(conn, order_json(conn, order))
  end

  def status(conn, %{"id" => id} = params) do
    with {:ok, order} <- my_order(conn, id),
         :ok <- Policy.authorize(:update_order, me(conn), order),
         {:ok, order} <- Commerce.transition(order, me(conn), params["status"], params["reason"]),
         do: json(conn, order_json(conn, order))
  end

  def review(conn, %{"id" => id} = params) do
    with {:ok, order} <- my_order(conn, id),
         :ok <- Policy.authorize(:review_order, me(conn), order),
         {:ok, r} <- Commerce.review(order, me(conn), params),
         do:
           created(conn, %{
             id: r.id,
             order_id: r.order_id,
             shop_id: r.shop_id,
             rating: r.rating,
             text: r.text,
             inserted_at: r.inserted_at
           })
  end

  # Someone else's order is a 404.
  defp my_order(conn, id) do
    with {:ok, order} <- Commerce.get_order(id) do
      case Policy.authorize(:view_order, me(conn), order) do
        :ok -> {:ok, order}
        _ -> {:error, :not_found}
      end
    end
  end

  defp order_json(conn, order) do
    viewer = if order.seller_id == me(conn).id, do: :shop, else: :buyer
    upi = if viewer == :buyer, do: Commerce.upi_link(order, order.shop)
    Map.put(Views.order(order, viewer), :upi_link, upi)
  end

  defp idempotency_key(conn) do
    case get_req_header(conn, "idempotency-key") do
      [key] when byte_size(key) in 8..128 ->
        {:ok, key}

      _ ->
        {:error, {:validation, %{"idempotency-key": ["header is required (8-128 characters)"]}}}
    end
  end
end
