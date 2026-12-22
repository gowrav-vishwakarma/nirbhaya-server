defmodule SosBharat.Search.Synonyms do
  @moduledoc """
  Words that mean the same in a search (docs/api.md §7.2): `term -> canonical`. Terms that share
  a canonical form one group. The starting list is `priv/search_words.txt`; the table
  `search_synonyms` is what the server reads, and admins can add to it. Cached; admin writes
  clear the cache.
  """
  import Ecto.Query

  alias SosBharat.{Cache, Repo}
  alias SosBharat.Search.{Query, Synonym, Words}

  @cache_key :search_synonyms

  @external_resource Path.expand("../../../priv/search_words.txt", __DIR__)
  @groups @external_resource
          |> File.read!()
          |> String.split("\n", trim: true)
          |> Enum.reject(&String.starts_with?(&1, "#"))
          |> Enum.map(fn line ->
            [canonical, terms] = String.split(line, ":", parts: 2)
            {String.trim(canonical), terms |> String.split(",") |> Enum.map(&String.trim/1)}
          end)

  @doc "The starting `{term, canonical}` pairs, normalised (migrations and seeds insert them)."
  def defaults do
    for {canonical, terms} <- @groups, term <- [canonical | terms], uniq: true do
      {normalize(term), normalize(canonical)}
    end
  end

  @doc "Adds the starting list; a listed term moves to its listed group, admins' own words stay."
  def insert_defaults(repo \\ Repo) do
    now = DateTime.utc_now()

    rows =
      for {term, canonical} <- defaults(),
          do: %{term: term, canonical: canonical, inserted_at: now, updated_at: now}

    repo.insert_all("search_synonyms", rows,
      on_conflict: {:replace, [:canonical, :updated_at]},
      conflict_target: [:term]
    )
  end

  defdelegate normalize(text), to: Words

  # ------------------------------------------------------------------ lookup

  @doc "The word list prepared for lookups: by sound, and by sound without the final vowel."
  def index do
    Cache.fetch(@cache_key, :timer.minutes(10), fn ->
      rows = Repo.all(from s in Synonym, select: {s.term, s.canonical})

      groups =
        rows
        |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
        |> Map.new(fn {canonical, terms} -> {canonical, Enum.uniq([canonical | terms])} end)

      keyed = for {term, canonical} <- rows, do: {key(term), canonical}

      %{
        groups: groups,
        exact: Map.new(rows),
        sound: Enum.group_by(keyed, &elem(&1, 0), &elem(&1, 1)),
        stem:
          for({key, canonical} <- keyed, stem = Words.stem(key), do: {stem, canonical})
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      }
    end)
  end

  defp key(text), do: text |> Query.key_words() |> Enum.join(" ") |> Words.sound()

  @doc "`{:known, terms}` when the text is a listed term, as written or by its sound."
  def known(text, index) do
    key = key(text)

    found =
      case index.exact do
        %{^text => canonical} -> [canonical]
        _ -> index.sound[key] || index.stem[Words.stem(key) || key] || without_ending(text, index)
      end

    if found, do: {:known, terms(found, index)}
  end

  # Gujarati joins "of" and "in" to the word: દવાની, ઘઉંનો.
  defp without_ending(text, index) do
    short = String.replace(text, ~r/(ની|નો|ના|નું|નાં|માં)$/u, "")
    if short != text and short != "", do: index.sound[key(short)]
  end

  @doc "`{:new, terms}` when the text is a listed term with a typing mistake."
  def similar(text, index) do
    key = key(text)

    case for {k, canonicals} <- index.sound, Words.close?(key, k), c <- canonicals, do: c do
      [] -> nil
      found -> {:new, terms(found, index)}
    end
  end

  @doc "The terms of every group with a term that starts like `text` (typeahead)."
  def starting(text, index) do
    key = key(text)

    if String.length(key) >= 2 do
      # The nearest to being fully typed first; a few are enough for eight suggestions.
      index.sound
      |> Enum.filter(fn {k, _} -> String.starts_with?(k, key) end)
      |> Enum.sort_by(fn {k, _} -> {String.length(k), k} end)
      |> Enum.flat_map(&elem(&1, 1))
      |> Enum.uniq()
      |> Enum.take(4)
      |> terms(index)
    else
      []
    end
  end

  defp terms(canonicals, index),
    do: canonicals |> Enum.uniq() |> Enum.flat_map(&index.groups[&1]) |> Enum.uniq()

  # ------------------------------------------------------------------ admin CRUD

  def list(params) do
    q = from(s in Synonym)

    q =
      case normalize(params["q"]) do
        "" ->
          q

        t ->
          like = "%" <> String.replace(t, ~r/([\\%_])/, "\\\\\\1") <> "%"
          from s in q, where: like(s.term, ^like) or like(s.canonical, ^like)
      end

    SosBharat.Pagination.by_id_desc(q, params)
  end

  def get(id), do: Repo.get(Synonym, id)

  def create(params), do: %Synonym{} |> Synonym.changeset(params) |> Repo.insert() |> clear()

  def update(%Synonym{} = s, params),
    do: s |> Synonym.changeset(params) |> Repo.update() |> clear()

  def delete(%Synonym{} = s), do: s |> Repo.delete() |> clear()

  defp clear(result) do
    Cache.delete(@cache_key)
    result
  end
end
