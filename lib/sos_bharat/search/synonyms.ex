defmodule SosBharat.Search.Synonyms do
  @moduledoc """
  Search synonyms (docs/api.md §7.2): `term -> canonical`. All terms that share a canonical form
  one group, and a query that contains any term of a group is also run with every other term
  of that group (and the canonical). Terms are stored normalised (`normalize/1`, the same rules
  as the SQL `sb_norm`). The table is small and cached; admin writes clear the cache.
  """
  import Ecto.Query

  alias SosBharat.{Cache, Repo}
  alias SosBharat.Search.Synonym

  @cache_key :search_synonyms
  @max_variants 16

  # {canonical, [terms]}: English canonical, Hinglish, Hindi (Devanagari), Gujarati.
  @groups [
    {"atta",
     [
       "aata",
       "flour",
       "wheat flour",
       "gehun ka atta",
       "gehu atta",
       "आटा",
       "गेहूं का आटा",
       "આટો",
       "લોટ",
       "ઘઉંનો લોટ"
     ]},
    {"milk", ["doodh", "dudh", "दूध", "દૂધ"]},
    {"medicine", ["dawai", "dawa", "davai", "tablet", "दवा", "दवाई", "દવા"]},
    {"pharmacy", ["chemist", "medical store", "medical", "केमिस्ट", "મેડિકલ"]},
    {"rice", ["chawal", "chaval", "चावल", "ચોખા"]},
    {"vegetables", ["sabzi", "sabji", "subzi", "सब्ज़ी", "सब्जी", "શાક", "શાકભાજી"]},
    {"fruits", ["phal", "fal", "फल", "ફળ"]},
    {"shoes", ["joote", "joota", "जूते", "जूता", "બૂટ", "footwear"]},
    {"slippers", ["chappal", "चप्पल", "ચંપલ"]},
    {"dal", ["daal", "lentils", "pulses", "दाल", "દાળ"]},
    {"oil", ["tel", "तेल", "તેલ", "cooking oil"]},
    {"sugar", ["cheeni", "chini", "shakkar", "चीनी", "शक्कर", "ખાંડ"]},
    {"salt", ["namak", "नमक", "મીઠું"]},
    {"eggs", ["egg", "anda", "ande", "अंडा", "अंडे", "ઈંડા"]},
    {"bread", ["pav", "double roti", "ब्रेड", "પાઉં"]},
    {"ghee", ["घी", "ઘી"]},
    {"curd", ["dahi", "yogurt", "दही", "દહીં"]},
    {"paneer", ["cottage cheese", "पनीर", "પનીર"]},
    {"soap", ["sabun", "साबुन", "સાબુ"]},
    {"spices", ["masala", "मसाला", "મસાલા"]},
    {"tea", ["chai", "chaha", "चाय", "ચા"]},
    {"grocery", ["kirana", "kirana store", "किराना", "કરિયાણું"]},
    {"clothes", ["kapde", "kapda", "कपड़े", "કપડાં"]},
    {"water", ["pani", "paani", "पानी", "પાણી"]},
    {"onion", ["pyaz", "pyaaz", "kanda", "प्याज", "ડુંગળી"]},
    {"potato", ["aloo", "alu", "बटाटा", "आलू", "બટાકા"]},
    {"tomato", ["tamatar", "टमाटर", "ટામેટા"]},
    {"electrician", ["bijli wala", "बिजली", "इलेक्ट्रीशियन", "ઇલેક્ટ્રિશિયન"]},
    {"plumber", ["nal wala", "प्लंबर", "પ્લમ્બર"]},
    {"ac repair", ["ac service", "ac mechanic", "एसी रिपेयर"]},
    {"tailor", ["darzi", "darji", "दर्जी", "દરજી"]},
    {"stationery", ["copy", "notebook", "kitab", "किताब", "કોપી"]}
  ]

  @doc "The default pairs `{term, canonical}` (migration and seeds insert them)."
  def defaults do
    for {canonical, terms} <- @groups, term <- [canonical | terms], uniq: true do
      {normalize(term), normalize(canonical)}
    end
  end

  @doc "Lowercase, punctuation and spaces collapsed to one space (same as SQL `sb_norm`)."
  def normalize(nil), do: ""

  def normalize(text) when is_binary(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[\p{P}\p{S}\s]+/u, " ")
    |> String.trim()
  end

  @doc """
  Query variants: the normalised query plus one variant per synonym of each group term it
  contains (whole words). At most #{@max_variants}.
  """
  def variants(qn) do
    padded = " " <> qn <> " "

    alternatives =
      for {term, group} <- table(),
          String.contains?(padded, " " <> term <> " "),
          alt <- group,
          alt != term do
        String.replace(padded, " " <> term <> " ", " " <> alt <> " ") |> String.trim()
      end

    Enum.take(Enum.uniq([qn | alternatives]), @max_variants)
  end

  # [{term, [all terms of its group, canonical included]}]
  defp table do
    Cache.fetch(@cache_key, :timer.minutes(10), fn ->
      rows = Repo.all(from s in Synonym, select: {s.term, s.canonical})
      groups = Enum.group_by(rows, &elem(&1, 1), &elem(&1, 0))

      Enum.map(rows, fn {term, canonical} ->
        {term, Enum.uniq([canonical | Map.get(groups, canonical, [])])}
      end)
    end)
  end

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
