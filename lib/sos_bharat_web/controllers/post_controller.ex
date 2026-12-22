defmodule SosBharatWeb.PostController do
  use SosBharatWeb, :controller
  alias SosBharat.Community

  def feed(conn, params) do
    with {:ok, items, next} <- Community.feed(me(conn), params),
         do: json(conn, Views.page(items, next, &Views.feed_item/1))
  end

  def show(conn, %{"id" => id}) do
    with {:ok, post} <- Community.get_post(id, me(conn)),
         do: json(conn, Views.post(post, viewer_flags(conn, post)))
  end

  defp viewer_flags(conn, post),
    do: %{
      liked: Community.liked?(me(conn), post),
      going: Community.going?(me(conn), post),
      top_comment: Community.top_comment(post)
    }

  # GET /posts/categories?kind=job|help (public). Inactive ones stay listed so old posts keep a label.
  def categories(conn, params) do
    kind = params["kind"]

    if kind in SosBharat.Community.Category.kinds() do
      data =
        Enum.map(
          SosBharat.Community.ModerationLists.labels(kind),
          &%{key: &1.key, names: &1.names, active: &1.active}
        )

      json(conn, %{kind: kind, data: data})
    else
      {:error, {:validation, %{kind: ["must be job or help"]}}}
    end
  end

  # POST /posts/:id/close: the author marks it done (filled, sold, found).
  def close(conn, %{"id" => id}) do
    with {:ok, post} <- owned(conn, id, :update_post),
         {:ok, post} <- Community.close_post(post),
         do: json(conn, Views.post(post))
  end

  def create(conn, params) do
    with {:ok, post} <- Community.create_post(me(conn), params),
         do: created(conn, Views.post(post))
  end

  def update(conn, %{"id" => id} = params) do
    with {:ok, post} <- owned(conn, id, :update_post),
         {:ok, post} <- Community.update_post(post, me(conn), params),
         do: json(conn, Views.post(post, viewer_flags(conn, post)))
  end

  def delete(conn, %{"id" => id}) do
    with {:ok, post} <- owned(conn, id, :delete_post),
         {:ok, _} <- Community.delete_post(post),
         do: no_content(conn)
  end

  def like(conn, %{"id" => id}) do
    with {:ok, post} <- Community.get_post(id),
         {:ok, count} <- Community.like(post, me(conn)),
         do: json(conn, %{liked: true, likes_count: count})
  end

  def unlike(conn, %{"id" => id}) do
    with {:ok, post} <- Community.get_post(id),
         {:ok, count} <- Community.unlike(post, me(conn)),
         do: json(conn, %{liked: false, likes_count: count})
  end

  # PUT/DELETE /posts/:id/rsvp: "I'm going" on an event.
  def rsvp(conn, %{"id" => id}) do
    with {:ok, post} <- Community.get_post(id),
         {:ok, count} <- Community.rsvp(post, me(conn)),
         do: json(conn, %{going: true, rsvp_count: count})
  end

  def unrsvp(conn, %{"id" => id}) do
    with {:ok, post} <- Community.get_post(id),
         {:ok, count} <- Community.unrsvp(post, me(conn)),
         do: json(conn, %{going: false, rsvp_count: count})
  end

  def likes(conn, %{"id" => id} = params) do
    with {:ok, post} <- Community.get_post(id),
         {:ok, rows, next} <- Community.likes(post, params) do
      json(
        conn,
        Views.page(
          rows,
          next,
          &%{user_id: &1.user_id, user: Views.user_card(&1.user), liked_at: &1.at}
        )
      )
    end
  end

  def share(conn, %{"id" => id}) do
    with {:ok, post} <- Community.get_post(id),
         {:ok, url} <- Community.share_post(post),
         do: json(conn, %{url: url})
  end

  def report(conn, %{"id" => id} = params) do
    with {:ok, post} <- Community.get_post(id),
         {:ok, :ok} <- Community.report_post(post, me(conn), params["reason"]),
         do: no_content(conn)
  end

  defp owned(conn, id, action) do
    with {:ok, post} <- Community.get_post(id, me(conn)),
         :ok <- Policy.authorize(action, me(conn), post),
         do: {:ok, post}
  end
end
