defmodule SosBharat.News do
  @moduledoc "News: public list/detail with translations, admin CRUD and the import job."
  import Ecto.Query
  require Logger
  alias SosBharat.{Clock, Pagination, Repo, Settings}
  alias SosBharat.News.{Article, Translation}
  alias SosBharat.News.Sources.NewsSource

  @categories ~w(general sports technology business entertainment science health lifestyle
    education politics startup)

  def categories, do: @categories

  @default_sources %{
    "rss" => [
      %{
        "url" => "https://timesofindia.indiatimes.com/rssfeeds/-2128936835.cms",
        "categories" => ["general"],
        "is_indian" => true
      }
    ],
    "mediastack" => %{"enabled" => false, "categories" => ~w(general health science technology)}
  }

  def sources, do: Settings.get("news.sources", @default_sources)
  def put_sources(value), do: Settings.put("news.sources", value)

  # ------------------------------------------------------------------ public

  def list(params, opts \\ []) do
    admin? = Keyword.get(opts, :admin, false)
    q = from(a in Article)

    q =
      if admin? do
        q
        |> filter(params["status"], fn q, s -> where(q, [a], a.status == ^s) end)
        |> filter(params["source"], fn q, s -> where(q, [a], a.source == ^s) end)
      else
        where(q, [a], a.status == "active")
      end

    q =
      q
      |> filter(params["category"], fn q, c -> where(q, [a], ^c in a.categories) end)
      |> then(fn q ->
        case params["type"] do
          "indian" -> where(q, [a], a.is_indian)
          "international" -> where(q, [a], not a.is_indian)
          _ -> q
        end
      end)

    limit = Pagination.limit(params)

    with {:ok, cursor} <- Pagination.decode(params["cursor"]),
         {:ok, cursor} <- time_cursor(cursor) do
      q =
        case cursor do
          [at, id] ->
            where(q, [a], a.published_at < ^at or (a.published_at == ^at and a.id < ^id))

          _ ->
            q
        end

      rows =
        q
        |> order_by([a], desc: a.published_at, desc: a.id)
        |> limit(^(limit + 1))
        |> Repo.all()
        |> preload_lang(params["lang"])

      Pagination.page(rows, limit, &[DateTime.to_iso8601(&1.published_at), &1.id])
    end
  end

  defp time_cursor(nil), do: {:ok, nil}

  defp time_cursor([at, id]) when is_binary(at) and is_integer(id) do
    with {:ok, at} <- Pagination.cursor_time(at), do: {:ok, [at, id]}
  end

  defp time_cursor(_), do: {:error, :bad_cursor}

  defp filter(q, v, _fun) when v in [nil, ""], do: q
  defp filter(q, v, fun) when is_binary(v), do: fun.(q, v)
  defp filter(q, _v, _fun), do: q

  defp preload_lang(rows, lang) when is_binary(lang) do
    Repo.preload(rows, translations: from(t in Translation, where: t.language == ^lang))
  end

  defp preload_lang(rows, _),
    do: Repo.preload(rows, translations: from(t in Translation, where: false))

  def get(id, lang, opts \\ []) do
    with {id, ""} <- Integer.parse(to_string(id)),
         %Article{} = a <- Repo.get(Article, id),
         true <- Keyword.get(opts, :admin, false) or a.status == "active" do
      {:ok, a |> List.wrap() |> preload_lang(lang) |> hd()}
    else
      _ -> {:error, :not_found}
    end
  end

  # ------------------------------------------------------------------ admin

  def create(attrs) do
    %Article{source: "admin", published_at: Clock.now()}
    |> Article.changeset(Map.drop(attrs, ["source_url"]))
    |> Repo.insert()
  end

  def update(%Article{} = a, attrs),
    do: a |> Article.changeset(Map.drop(attrs, ["source_url"])) |> Repo.update()

  def delete(%Article{} = a), do: Repo.delete(a)

  def put_translation(%Article{id: id}, lang, attrs) do
    if String.match?(to_string(lang), ~r/^[a-z]{2}$/) do
      (Repo.get_by(Translation, news_id: id, language: lang) ||
         %Translation{news_id: id, language: lang})
      |> Translation.changeset(attrs)
      |> Repo.insert_or_update()
    else
      {:error, {:validation, %{lang: ["must be a 2-letter language code"]}}}
    end
  end

  def delete_translation(%Article{id: id}, lang) do
    from(t in Translation, where: t.news_id == ^id and t.language == ^lang) |> Repo.delete_all()
    :ok
  end

  # ------------------------------------------------------------------ import

  @doc "Runs every configured source of `kind` (nil = all). Returns `{:ok, inserted}`."
  def fetch(kind \\ nil) do
    settings = sources()

    count =
      NewsSource.impls()
      |> Enum.filter(&(is_nil(kind) or &1.kind() == kind))
      |> Enum.map(fn source ->
        case source.fetch(settings) do
          {:ok, items} ->
            store(items, source.kind())

          {:error, reason} ->
            Logger.warning("[news] #{source.kind()} failed: #{inspect(reason, limit: 3)}")
            0
        end
      end)
      |> Enum.sum()

    {:ok, count}
  end

  @doc "Inserts items, skipping duplicates by source URL or (case-insensitive) title."
  def store(items, source) do
    Enum.count(items, fn item ->
      title = item[:title] |> to_string() |> String.slice(0, 300)

      exists? =
        Repo.exists?(
          from a in Article, where: fragment("lower(?)", a.title) == ^String.downcase(title)
        )

      if exists? or title == "" do
        false
      else
        cs =
          %Article{source: source, published_at: item[:published_at] || Clock.now()}
          |> Article.changeset(%{
            title: title,
            body: item[:body] || "",
            image_url: item[:image_url],
            categories: item[:categories] || ["general"],
            is_indian: Map.get(item, :is_indian, true),
            language: item[:language] || "en",
            source_url: item[:source_url]
          })

        match?(
          {:ok, %Article{id: id}} when not is_nil(id),
          Repo.insert(cs, on_conflict: :nothing)
        )
      end
    end)
  end
end
