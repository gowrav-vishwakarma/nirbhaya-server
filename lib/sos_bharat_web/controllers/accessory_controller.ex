defmodule SosBharatWeb.AccessoryController do
  use SosBharatWeb, :controller
  alias SosBharat.Accounts

  def index(conn, _),
    do: json(conn, %{data: Enum.map(Accounts.list_accessories(me(conn)), &Views.accessory/1)})

  def create(conn, params) do
    with {:ok, a} <- Accounts.create_accessory(me(conn), params),
         do: created(conn, Views.accessory(a))
  end

  def update(conn, %{"id" => id} = params) do
    with {:ok, a} <- fetch(conn, id, :update_accessory),
         {:ok, a} <- Accounts.update_accessory(a, params),
         do: json(conn, Views.accessory(a))
  end

  def delete(conn, %{"id" => id}) do
    with {:ok, a} <- fetch(conn, id, :delete_accessory),
         {:ok, _} <- Accounts.delete_accessory(a),
         do: no_content(conn)
  end

  defp fetch(conn, id, action),
    do:
      load(
        SosBharat.Repo.get(SosBharat.Accounts.Accessory, int_id(id)),
        &Policy.authorize(action, me(conn), &1)
      )
end
