defmodule SosBharatWeb.UserController do
  @moduledoc "Public profiles (with their shop, if any) and a user's posts."
  use SosBharatWeb, :controller
  alias SosBharat.{Accounts, Community}

  def show(conn, %{"id" => id}) do
    case Accounts.get_user(int_id(id)) do
      %{status: "active"} = u ->
        json(conn, Views.user_public(u, SosBharat.Commerce.shop_summary(u.id)))

      _ ->
        {:error, :not_found}
    end
  end

  def posts(conn, %{"id" => id} = params) do
    with {:ok, rows, next} <- Community.user_posts(int_id(id), params, me(conn)),
         do: json(conn, Views.page(rows, next, &Views.feed_item/1))
  end

  @doc "Minimal card to confirm a person before adding or vouching (§6.2). 20 lookups a day."
  def by_sos_id(conn, %{"code" => code}) do
    with {:ok, u} <- Accounts.lookup_sos_id(me(conn), code) do
      json(
        conn,
        Map.merge(Views.user_card(u), %{
          first_name: SosBharat.Accounts.User.first_name(u),
          is_verified_neighbour: false
        })
      )
    end
  end
end
