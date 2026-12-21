defmodule SosBharatWeb.NewsController do
  use SosBharatWeb, :controller
  alias SosBharat.News

  def index(conn, params) do
    with {:ok, rows, next} <- News.list(params),
         do: etag_json(conn, Views.page(rows, next, &Views.news/1), 120)
  end

  def show(conn, %{"id" => id} = params) do
    with {:ok, a} <- News.get(id, params["lang"]), do: etag_json(conn, Views.news(a), 300)
  end

  def categories(conn, _), do: etag_json(conn, %{data: News.categories()}, 3600)
end
