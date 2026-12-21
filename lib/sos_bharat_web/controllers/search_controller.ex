defmodule SosBharatWeb.SearchController do
  @moduledoc "Nearby search over products, shops and posts, and typeahead (docs/api.md §7)."
  use SosBharatWeb, :controller
  alias SosBharat.Search

  def nearby(conn, params) do
    with {:ok, results, next} <- Search.nearby(params),
         do: json(conn, Views.page(results, next, &Views.search_result/1))
  end

  def suggest(conn, params) do
    with {:ok, rows} <- Search.suggest(params), do: json(conn, %{data: rows})
  end
end
