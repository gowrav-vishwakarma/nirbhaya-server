defmodule SosBharatWeb.PlaceController do
  use SosBharatWeb, :controller
  alias SosBharat.{Repo, Safety}
  alias SosBharat.Safety.Place

  def index(conn, _),
    do: json(conn, %{data: Enum.map(Safety.list_places(me(conn)), &Views.place/1)})

  def create(conn, params) do
    with {:ok, p} <- Safety.create_place(me(conn), params), do: created(conn, Views.place(p))
  end

  def update(conn, %{"id" => id} = params) do
    with {:ok, p} <- fetch(conn, id, :update_place),
         {:ok, p} <- Safety.update_place(p, params),
         do: json(conn, Views.place(p))
  end

  def delete(conn, %{"id" => id}) do
    with {:ok, p} <- fetch(conn, id, :delete_place),
         {:ok, _} <- Safety.delete_place(p),
         do: no_content(conn)
  end

  def volunteers_nearby(conn, params) do
    with {:ok, rows} <- Safety.volunteers_nearby(me(conn), params), do: json(conn, %{data: rows})
  end

  defp fetch(conn, id, action) do
    place = Repo.get(Place, int_id(id))
    place = if place && place.kind == "volunteer", do: place
    load(place, &Policy.authorize(action, me(conn), &1))
  end
end
