defmodule SosBharat.Search.Query do
  @moduledoc """
  What a typed search means (docs/api.md §7.2). Turns "5 kg aata chahiye" into:

  * `words`: what must match, each `{tsquery, fuzzy}`. The tsquery holds the word, or every word
    of its synonym group; `fuzzy` is text for trigram matching of misspelt titles, or nil.
  * `extra`: a tsquery for quantities ("5 kg"): lifts matching products, never excludes others.
  * `text`: the meaningful words as typed, to rank titles that contain them higher.

  Steps: drop joining words (ka, ke, of), find known words and phrases (as written, then by
  sound, then with typing mistakes), drop filler (chahiye, near me, ki dukan, price), and move
  numbers with units to `extra`. If nothing is left, the typed words are used as they are.
  """
  alias SosBharat.Search.{Synonyms, Words}

  defstruct words: [], extra: nil, text: ""

  @joining MapSet.new(~w(
    ka ke ki ko se mein me main pe par of for and or aur in on at to with is hai h ho
    का के की को से में पर और है ना ની નો નું ને માં પર અને છે
  ) |> Enum.map(&Words.normalize/1))

  @filler MapSet.new(~w(
    a an the near nearby nearest nearme here around aas paas pass pas aaspaas najdik nazdik najdeek nazdeek yahan
    yaha local best good acha accha achha achhi badhiya sasta saste sasti cheap cheapest fresh taaza taza
    new naya nayi price prices rate rates cost daam dam bhav kitne kitna kitni rs rupees rupaye rupee
    chahiye chaiye chahie chahiy chaheye chaye chiye chahta chahti joie want need needed require required
    buy kharidna kharid lena leni milega milegi milta mil sakta get find search show dikhao batao kahan kaha
    kidhar where which who mujhe mujhko muje hume humko hame mera meri my i please plz pls bhai bhaiya ji
    sir madam wala wale wali vala vale vali walla shop shops store stores dukan dukaan dukaandar dukane market
    bazaar bazar open now online delivery home ghar packet pack pouch pcs piece pieces item items available
    karne karna karwana karwane karvana banane banwana kaam lagana koi some any kuch ek do
    चाहिए चाहिये चाहीए पास आस नजदीक यहां कहां सस्ता सस्ती अच्छा अच्छी ताजा भाव दाम कीमत दुकान दुकाने स्टोर बाजार
    वाला वाले वाली मुझे हमें कोई कुछ मिलेगा मिलेगी ठेला
    જોઈએ જોઇએ પાસે નજીક નજીકમાં અહીં ક્યાં સસ્તું સારું ભાવ કિંમત દુકાન સ્ટોર બજાર વાળો વાળા વાળી મને મારે કોઈ મળશે
  ) |> Enum.map(&Words.normalize/1))

  @units %{
    "kg" => ~w(kg kgs kilo kilos kilogram kilograms किलो केजी કિલો),
    "g" => ~w(g gm gms gram grams ग्राम ગ્રામ),
    "l" => ~w(l lt ltr litre litres liter liters लीटर લિટર લીટર),
    "ml" => ~w(ml मिली),
    "dozen" => ~w(dozen darjan दर्जन ડઝન)
  }
  @unit_of for {_, all} <- @units,
               u <- all,
               into: %{},
               do: {Words.normalize(u), Enum.map(all, &Words.normalize/1)}

  @max_words 6

  @doc "Parses a normalised query. With `prefix: true` the last word may still be half typed."
  def parse(qn, opts \\ []) do
    typed = String.split(qn, " ", trim: true)
    index = Synonyms.index()

    tokens = without(typed, @joining)
    {meaning, sizes} = tokens |> read(index, []) |> split_sizes()
    # "near me" alone, "5 kg" alone: better to look for exactly that than for nothing.
    meaning = if meaning == [], do: Enum.map(typed, &{:new, &1, []}), else: meaning
    meaning = meaning |> Enum.uniq() |> Enum.take(@max_words)

    %__MODULE__{
      words: meaning |> half_typed(index, opts[:prefix]) |> Enum.map(&word/1),
      extra: if(sizes != [], do: Enum.join(sizes, " | ")),
      text: Enum.map_join(meaning, " ", &elem(&1, 1))
    }
  end

  @doc "One tsquery that needs every word (for places that have a single text condition)."
  def tsquery(qn), do: qn |> parse() |> all()

  def all(%__MODULE__{words: words}), do: Enum.map_join(words, " & ", &"(#{elem(&1, 0)})")

  @doc "The words that carry no meaning of their own, so a synonym key can leave them out too."
  def key_words(text) do
    text |> String.split(" ", trim: true) |> without(@joining)
  end

  defp without(tokens, set) do
    case Enum.reject(tokens, &MapSet.member?(set, &1)) do
      [] -> tokens
      kept -> kept
    end
  end

  # ------------------------------------------------------------------ reading left to right

  # -> [{:known, typed, terms} | {:new, typed, terms_it_may_mean} | {:size, tsquery}]
  defp read([], _index, acc), do: Enum.reverse(acc)

  defp read([tok | rest] = tokens, index, acc) do
    with :error <- phrase(tokens, index, &Synonyms.known/2),
         :error <- size(tokens),
         :error <- filler(tokens),
         :error <- phrase(tokens, index, &Synonyms.similar/2) do
      read(rest, index, [{:new, tok, []} | acc])
    else
      {:skip, rest} -> read(rest, index, acc)
      {found, rest} -> read(rest, index, [found | acc])
    end
  end

  # The longest run of words (4 to 1) that the word list knows.
  defp phrase(tokens, index, lookup) do
    Enum.find_value(min(4, length(tokens))..1//-1, :error, fn n ->
      {run, rest} = Enum.split(tokens, n)
      typed = Enum.join(run, " ")

      case lookup.(typed, index) do
        {kind, terms} -> {{kind, typed, terms}, rest}
        nil -> nil
      end
    end)
  end

  defp size([n, unit | rest]) when is_map_key(@unit_of, unit) do
    if number?(n) do
      units = Enum.map_join(@unit_of[unit], " | ", &quoted/1)
      {{:size, "(#{quoted(n)} <-> (#{units}))"}, rest}
    else
      :error
    end
  end

  defp size([tok | rest]) do
    cond do
      is_map_key(@unit_of, tok) -> {:skip, rest}
      number?(tok) -> {{:size, quoted(tok)}, rest}
      true -> :error
    end
  end

  defp filler([tok | rest]), do: if(MapSet.member?(@filler, tok), do: {:skip, rest}, else: :error)

  defp number?(tok), do: String.match?(tok, ~r/^[0-9]+$/)

  defp split_sizes(read) do
    {sizes, meaning} = Enum.split_with(read, &(elem(&1, 0) == :size))
    {meaning, Enum.map(sizes, &elem(&1, 1))}
  end

  # "doo" -> also everything "doodh" means.
  defp half_typed(meaning, index, true) do
    {last, before} = List.pop_at(meaning, -1)

    case last do
      {_, typed, terms} ->
        before ++ [{:new, typed, Enum.uniq(terms ++ Synonyms.starting(typed, index))}]

      nil ->
        before
    end
  end

  defp half_typed(meaning, _index, _), do: meaning

  # ------------------------------------------------------------------ to SQL

  defp word({kind, typed, terms}) do
    own = if kind == :known, do: [], else: [typed | latin(typed)] |> Enum.uniq()

    ts =
      (Enum.map(own, &term(&1, :start)) ++ Enum.map(terms, &term(&1, :whole)))
      |> Enum.uniq()
      |> Enum.join(" | ")

    {ts, fuzzy(kind, typed)}
  end

  defp latin(typed) do
    if Words.indic?(typed),
      do: [typed |> Words.latin() |> String.replace("aa", "a") |> String.replace("oo", "u")],
      else: []
  end

  # Titles are misspelt too, but short or well-known words would match far too much
  # ("rice" and "price"), so only longer ones are compared by letters.
  defp fuzzy(kind, typed) do
    text = List.last([typed | latin(typed)])
    if String.length(text) >= if(kind == :known, do: 6, else: 4), do: text
  end

  # A typed word matches the start of longer words. A synonym matches whole words (and the
  # English plural): "tel" must not find "television".
  defp term(text, how) do
    text
    |> String.split(" ", trim: true)
    |> Enum.map_join(" & ", fn w ->
      cond do
        how == :start and String.length(w) >= 3 ->
          quoted(w) <> ":*"

        how == :whole and String.length(w) >= 6 ->
          quoted(w) <> ":*"

        how == :whole and String.match?(w, ~r/^[a-z]{3,}$/) ->
          "(#{quoted(w)} | #{quoted(w <> "s")})"

        true ->
          quoted(w)
      end
    end)
    |> then(&"(#{&1})")
  end

  # Normalised words have no quotes or backslashes left.
  defp quoted(w), do: "'" <> w <> "'"
end
