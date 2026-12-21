defmodule SosBharat.Community.ModerationLists do
  @moduledoc """
  Post categories and banned phrases (§9.1, §9.7): read often, changed rarely, so they are cached
  for a minute and the cache is dropped on every admin change.
  """
  import Ecto.Query
  alias SosBharat.{Cache, Repo}
  alias SosBharat.Community.{BannedPhrase, Category}

  @ttl :timer.minutes(1)

  # ------------------------------------------------------------------ categories

  @doc "Active categories of `kind`, in display order."
  def categories(kind) do
    Cache.fetch({:post_categories, kind}, @ttl, fn ->
      Repo.all(
        from c in Category,
          where: c.kind == ^kind and c.active,
          order_by: [c.position, c.key]
      )
    end)
  end

  def category_keys(kind), do: Enum.map(categories(kind), & &1.key)

  @doc "Every category of `kind`, active or not (old posts keep their label), cached."
  def labels(kind) do
    Cache.fetch({:post_category_labels, kind}, @ttl, fn ->
      Repo.all(from c in Category, where: c.kind == ^kind, order_by: [c.position, c.key])
    end)
  end

  def all_categories(kind) do
    q = from c in Category, order_by: [c.kind, c.position, c.key]
    q = if kind in Category.kinds(), do: where(q, [c], c.kind == ^kind), else: q
    Repo.all(q)
  end

  @doc "Posts (any status) per category key of `kind`: `%{key => count}`."
  def posts_per_category(kind) do
    from(p in SosBharat.Community.Post,
      where: p.kind == ^kind,
      group_by: fragment("?->>'category'", p.details),
      select: {fragment("?->>'category'", p.details), count(p.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  def get_category(id), do: Repo.get(Category, id)

  def create_category(attrs),
    do: %Category{} |> Category.changeset(attrs) |> Repo.insert() |> tap(&flush/1)

  @fallback "other"

  @doc "Names, position and active can change; kind and key can't (posts store the key)."
  def update_category(%Category{} = c, attrs) do
    if c.key == @fallback and attrs["active"] == false do
      fallback_error()
    else
      c |> Category.changeset(Map.drop(attrs, ["kind", "key"])) |> Repo.update() |> tap(&flush/1)
    end
  end

  @doc """
  Deletes a category. If posts use it, `move_to` (another key of the same kind) is required and
  those posts move there first; otherwise `{:error, {:conflict, "in_use", _}}`.
  """
  def delete_category(%Category{} = c, move_to \\ nil) do
    used = Map.get(posts_per_category(c.kind), c.key, 0)

    cond do
      c.key == @fallback ->
        fallback_error()

      used > 0 and move_to in [nil, ""] ->
        {:error,
         {:conflict, "in_use",
          "#{used} posts use this category. Turn it off, or choose a category to move them to."}}

      used > 0 and (move_to == c.key or move_to not in Enum.map(labels(c.kind), & &1.key)) ->
        {:error, {:validation, %{move_to: ["must be another category of the same kind"]}}}

      true ->
        Repo.transaction(fn ->
          moved =
            if used > 0 do
              {n, _} =
                from(p in SosBharat.Community.Post,
                  where: p.kind == ^c.kind and fragment("?->>'category' = ?", p.details, ^c.key),
                  update: [
                    set: [
                      details:
                        fragment(
                          "jsonb_set(?, '{category}', to_jsonb(?::text))",
                          p.details,
                          ^move_to
                        )
                    ]
                  ]
                )
                |> Repo.update_all([])

              n
            else
              0
            end

          Repo.delete!(c)
          moved
        end)
        |> tap(&flush/1)
    end
  end

  defp fallback_error,
    do:
      {:error,
       {:unprocessable, "fallback_category",
        "\"Other\" is the fallback category and can't be turned off or deleted."}}

  # ------------------------------------------------------------------ banned phrases

  def phrases do
    Cache.fetch(:banned_phrases, @ttl, fn ->
      Repo.all(from b in BannedPhrase, select: b.phrase) |> Enum.map(&normalize/1)
    end)
  end

  def list_phrases, do: Repo.all(from b in BannedPhrase, order_by: [asc: b.phrase])
  def get_phrase(id), do: Repo.get(BannedPhrase, id)

  def create_phrase(attrs),
    do: %BannedPhrase{} |> BannedPhrase.changeset(attrs) |> Repo.insert() |> tap(&flush/1)

  def delete_phrase(%BannedPhrase{} = b), do: Repo.delete(b) |> tap(&flush/1)

  @doc "Posts held for each phrase in the last 30 days: `%{normalized phrase => count}`."
  def phrase_hits_30d do
    since = DateTime.add(SosBharat.Clock.now(), -30 * 86_400)

    from(p in SosBharat.Community.Post,
      where: p.inserted_at > ^since and like(p.review_reason, "banned_phrase: %"),
      group_by: p.review_reason,
      select: {p.review_reason, count(p.id)}
    )
    |> Repo.all()
    |> Map.new(fn {"banned_phrase: " <> phrase, n} -> {phrase, n} end)
  end

  def normalized(phrase), do: normalize(phrase)

  @doc "The first banned phrase found in `text` (case and spacing ignored), or nil."
  def banned_phrase_in(text) when is_binary(text) do
    haystack = normalize(text)
    Enum.find(phrases(), &String.contains?(haystack, &1))
  end

  def banned_phrase_in(_), do: nil

  defp normalize(s), do: s |> String.downcase() |> String.replace(~r/\s+/u, " ") |> String.trim()

  defp flush(_result) do
    Cache.delete(:banned_phrases)

    Enum.each(Category.kinds(), fn k ->
      Cache.delete({:post_categories, k})
      Cache.delete({:post_category_labels, k})
    end)
  end
end
