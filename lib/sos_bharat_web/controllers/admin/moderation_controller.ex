defmodule SosBharatWeb.Admin.ModerationController do
  @moduledoc "Admin (§9.7): post categories (job, help) and banned phrases, permission `config.write`."
  use SosBharatWeb, :controller
  alias SosBharat.AuditLog
  alias SosBharat.Community.{BannedPhrase, Category, ModerationLists}

  defp permit(conn), do: Policy.authorize(:admin, admin(conn), "config.write")

  defp audit(conn, action, target, meta),
    do: AuditLog.record({:admin, admin(conn).id}, action, target, meta, ip(conn))

  # ---------------------------------------------------------------- categories

  # GET /post-categories?kind=job|help
  def categories(conn, params) do
    with :ok <- permit(conn) do
      kinds = if params["kind"] in Category.kinds(), do: [params["kind"]], else: Category.kinds()
      counts = Map.new(kinds, &{&1, ModerationLists.posts_per_category(&1)})

      data =
        kinds
        |> Enum.flat_map(&ModerationLists.all_categories/1)
        |> Enum.map(&category(&1, counts[&1.kind][&1.key] || 0))

      json(conn, %{data: data})
    end
  end

  # POST /post-categories {kind, key, names:{en,hi,gu}, position?, active?}
  def create_category(conn, params) do
    with :ok <- permit(conn),
         {:ok, c} <- ModerationLists.create_category(params) do
      audit(conn, "post_category.created", {:post_category, c.id}, %{kind: c.kind, key: c.key})
      created(conn, category(c, 0))
    end
  end

  # PATCH /post-categories/:id {names?, position?, active?}
  def update_category(conn, %{"id" => id} = params) do
    with :ok <- permit(conn),
         {:ok, c} <- fetch_category(id),
         {:ok, c} <- ModerationLists.update_category(c, params) do
      audit(
        conn,
        "post_category.updated",
        {:post_category, c.id},
        Map.take(params, ~w(names position active))
      )

      json(conn, category(c, ModerationLists.posts_per_category(c.kind)[c.key] || 0))
    end
  end

  # DELETE /post-categories/:id?move_to=other
  def delete_category(conn, %{"id" => id} = params) do
    with :ok <- permit(conn),
         {:ok, c} <- fetch_category(id),
         {:ok, moved} <- ModerationLists.delete_category(c, params["move_to"]) do
      audit(conn, "post_category.deleted", {:post_category, c.id}, %{
        kind: c.kind,
        key: c.key,
        moved_posts: moved,
        move_to: params["move_to"]
      })

      json(conn, %{moved_posts: moved})
    end
  end

  defp fetch_category(id) do
    case ModerationLists.get_category(int_id(id)) do
      %Category{} = c -> {:ok, c}
      nil -> {:error, :not_found}
    end
  end

  defp category(c, posts_count) do
    %{
      id: c.id,
      kind: c.kind,
      key: c.key,
      names: c.names,
      position: c.position,
      active: c.active,
      posts_count: posts_count
    }
  end

  # ---------------------------------------------------------------- banned phrases

  def phrases(conn, _) do
    with :ok <- permit(conn) do
      hits = ModerationLists.phrase_hits_30d()

      json(conn, %{
        data:
          Enum.map(ModerationLists.list_phrases(), fn b ->
            phrase(b, Map.get(hits, ModerationLists.normalized(b.phrase), 0))
          end)
      })
    end
  end

  # POST /banned-phrases {phrase, note?}
  def create_phrase(conn, params) do
    with :ok <- permit(conn),
         {:ok, b} <- ModerationLists.create_phrase(params) do
      audit(conn, "banned_phrase.created", {:banned_phrase, b.id}, %{phrase: b.phrase})
      created(conn, phrase(b, 0))
    end
  end

  def delete_phrase(conn, %{"id" => id}) do
    with :ok <- permit(conn),
         %BannedPhrase{} = b <- ModerationLists.get_phrase(int_id(id)) || {:error, :not_found},
         {:ok, b} <- ModerationLists.delete_phrase(b) do
      audit(conn, "banned_phrase.deleted", {:banned_phrase, b.id}, %{phrase: b.phrase})
      send_resp(conn, 204, "")
    end
  end

  defp phrase(b, hits),
    do: %{id: b.id, phrase: b.phrase, note: b.note, hits_30d: hits, inserted_at: b.inserted_at}
end
