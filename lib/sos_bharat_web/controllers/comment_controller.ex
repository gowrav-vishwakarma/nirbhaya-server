defmodule SosBharatWeb.CommentController do
  use SosBharatWeb, :controller
  alias SosBharat.Community

  def index(conn, %{"post_id" => pid} = params) do
    with {:ok, post} <- Community.get_post(pid),
         {:ok, rows, next} <- Community.list_comments(post, params) do
      liked = Community.liked_comment_ids(me(conn), Enum.map(rows, & &1.id))
      row = &Map.put(Views.comment(&1), :liked, MapSet.member?(liked, &1.id))
      json(conn, Views.page(rows, next, row))
    end
  end

  def create(conn, %{"post_id" => pid} = params) do
    with {:ok, post} <- Community.get_post(pid),
         {:ok, c} <- Community.create_comment(post, me(conn), params),
         do: created(conn, Views.comment(c))
  end

  def delete(conn, %{"id" => id}) do
    with {:ok, c} <- Community.get_comment(id),
         :ok <- Policy.authorize(:delete_comment, me(conn), c),
         {:ok, _} <- Community.delete_comment(c),
         do: no_content(conn)
  end

  def like(conn, %{"id" => id}) do
    with {:ok, c} <- Community.get_comment(id),
         {:ok, n} <- Community.like_comment(c, me(conn)),
         do: json(conn, %{liked: true, likes_count: n})
  end

  def unlike(conn, %{"id" => id}) do
    with {:ok, c} <- Community.get_comment(id),
         {:ok, n} <- Community.unlike_comment(c, me(conn)),
         do: json(conn, %{liked: false, likes_count: n})
  end
end
