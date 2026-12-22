defmodule SosBharat.Search.Words do
  @moduledoc """
  Pure text helpers for search: normalising (the same rules as the SQL `sb_norm`), "sounds the
  same" keys for Hinglish spellings, Hindi/Gujarati letters to Latin, and typing-mistake distance.
  """

  @digits Map.new(
            Enum.zip(~w(० १ २ ३ ४ ५ ६ ७ ८ ९), 0..9) ++ Enum.zip(~w(૦ ૧ ૨ ૩ ૪ ૫ ૬ ૭ ૮ ૯), 0..9),
            fn {k, v} -> {k, Integer.to_string(v)} end
          )

  # Same letter written two ways: chandrabindu/anusvara. Removed: nukta, joiners, apostrophes.
  @replace Map.merge(@digits, %{
             "\u0901" => "\u0902",
             "\u0A81" => "\u0A82",
             "\u093C" => "",
             "\u0ABC" => "",
             "\u200C" => "",
             "\u200D" => "",
             "'" => "",
             "’" => ""
           })
  @replace_keys Map.keys(@replace)

  @doc """
  Lowercase, one spelling per letter, "5kg" split into "5 kg", punctuation to one space.
  Must give the same result as the SQL function `sb_norm` (a test compares them).
  """
  def normalize(nil), do: ""

  def normalize(text) when is_binary(text) do
    text
    |> String.downcase()
    |> String.normalize(:nfc)
    |> String.replace(@replace_keys, &Map.fetch!(@replace, &1))
    |> String.replace(~r/([0-9])(\p{L})/u, "\\1 \\2")
    |> String.replace(~r/[\p{P}\p{S}\s]+/u, " ")
    |> String.trim()
  end

  # ------------------------------------------------------------------ sound key

  @doc """
  A key that is equal for words that sound the same: "doodh"/"dudh", "panir"/"paneer",
  "ice cream"/"icecream", "दूध"/"dudh".
  """
  def sound(text) do
    text
    |> latin()
    |> String.replace(" ", "")
    |> String.replace(~r/c(?=[eiy])/, "s")
    |> String.replace(~w(aa ee oo ph sh ck ch), fn
      "aa" -> "a"
      "ee" -> "i"
      "oo" -> "u"
      "ph" -> "f"
      "sh" -> "s"
      "ck" -> "k"
      "ch" -> "C"
    end)
    |> String.replace(~w(c q w z y x), fn
      "c" -> "k"
      "q" -> "k"
      "w" -> "v"
      "z" -> "j"
      "y" -> "i"
      "x" -> "ks"
    end)
    |> String.replace("Ch", "C")
    |> String.replace(~r/(.)\1+/u, "\\1")
  end

  @doc "The sound key without a final a/e, so kela/kele and joota/joote meet. Nil when too short."
  def stem(sound) do
    s = String.replace(sound, ~r/[ae]$/, "")
    if s != sound and byte_size(s) >= 3, do: s
  end

  # ------------------------------------------------------------------ Hindi/Gujarati -> Latin

  @consonants Map.new(
                Enum.zip(
                  ~w(क ख ग घ ङ च छ ज झ ञ ट ठ ड ढ ण त थ द ध न प फ ब भ म य र ल ळ व श ष स ह),
                  ~w(k kh g gh n ch chh j jh n t th d dh n t th d dh n p ph b bh m y r l l v sh sh s h)
                )
              )
  @vowels Map.new(Enum.zip(~w(अ आ इ ई उ ऊ ऋ ए ऐ ऍ ओ औ ऑ), ~w(a aa i ee u oo ri e ai e o au o)))
  @signs %{
    "ा" => "aa",
    "ि" => "i",
    "ी" => "ee",
    "ु" => "u",
    "ू" => "oo",
    "ृ" => "ri",
    "े" => "e",
    "ै" => "ai",
    "ॅ" => "e",
    "ो" => "o",
    "ौ" => "au",
    "ॉ" => "o",
    "्" => ""
  }

  @doc "Hindi or Gujarati letters written in Latin (\"शर्मा\" -> \"sharmaa\"); other text unchanged."
  def latin(text) do
    if indic?(text) do
      text
      |> String.normalize(:nfd)
      |> String.split(" ", trim: true)
      |> Enum.map_join(" ", &(&1 |> devanagari() |> letters([]) |> IO.iodata_to_binary()))
    else
      text
    end
  end

  def indic?(text), do: String.match?(text, ~r/[\x{0900}-\x{097F}\x{0A80}-\x{0AFF}]/u)

  # Gujarati letters sit exactly 0x180 after the same Devanagari letters.
  defp devanagari(word) do
    for <<c::utf8 <- word>>,
      do: if(c in 0x0A80..0x0AFF, do: <<c - 0x180::utf8>>, else: <<c::utf8>>)
  end

  defp letters([], acc), do: Enum.reverse(acc)

  defp letters([c | rest], acc) when is_map_key(@consonants, c) do
    # A consonant carries an "a" unless a vowel sign follows or the word ends.
    a = if rest == [] or is_map_key(@signs, hd(rest)), do: "", else: "a"
    letters(rest, [[@consonants[c], a] | acc])
  end

  defp letters([c | rest], acc) when is_map_key(@signs, c), do: letters(rest, [@signs[c] | acc])
  defp letters([c | rest], acc) when is_map_key(@vowels, c), do: letters(rest, [@vowels[c] | acc])
  defp letters(["ं" | rest], acc), do: letters(rest, ["n" | acc])
  defp letters([c | rest], acc) when c in ["़", "ः"], do: letters(rest, acc)
  defp letters([c | rest], acc), do: letters(rest, [c | acc])

  # ------------------------------------------------------------------ typing mistakes

  @doc """
  Is `b` what was meant by `a`? One mistake from 5 letters, two from 9; a 4-letter word may only
  have lost a letter ("namk"). The first letter must be right.
  """
  def close?(a, b) do
    n = String.length(a)

    allowed =
      cond do
        n >= 9 -> 2
        n >= 5 or (n == 4 and String.length(b) == 5) -> 1
        true -> 0
      end

    allowed > 0 and String.first(a) == String.first(b) and
      abs(n - String.length(b)) <= allowed and
      distance(String.graphemes(a), String.graphemes(b)) <= allowed
  end

  # Edit distance where swapping two neighbouring letters ("moblie") counts as one mistake.
  defp distance(a, b) do
    first = Enum.to_list(0..length(b))

    {row, _, _} =
      Enum.reduce(a, {first, nil, nil}, fn ca, {prev, prev2, before} ->
        {next_row(ca, before, b, prev, prev2), prev, ca}
      end)

    List.last(row)
  end

  defp next_row(ca, before, b, [p0 | _] = prev, prev2) do
    # `two_ago` walks prev2 from its first cell once b has a previous letter.
    {row, _, _, _, _} =
      Enum.reduce(b, {[p0 + 1], prev, prev2, nil, p0 + 1}, fn cb,
                                                              {acc, [diag, up | _] = p, two, cb1,
                                                               left} ->
        cost = if ca == cb, do: 0, else: 1
        best = min(min(left + 1, up + 1), diag + cost)

        best =
          if two && cb1 && ca == cb1 && before == cb,
            do: min(best, hd(two) + 1),
            else: best

        two = if two && cb1, do: tl(two), else: two
        {[best | acc], tl(p), two, cb, best}
      end)

    Enum.reverse(row)
  end
end
