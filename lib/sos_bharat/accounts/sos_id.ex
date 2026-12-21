defmodule SosBharat.Accounts.SosId do
  @moduledoc """
  The public SOS ID (docs/api.md §6.1): how people find, add and rate each other without phone
  numbers. It is also the referral code.

  * Stored normalised: upper case, letters and digits only. Unique.
  * New codes: 6 characters from an unambiguous alphabet (no 0/O/1/I/L).
  * Imported v2 codes (`referralId`) are kept as they are (normalised), so shared codes still work.
  * Shown grouped: `SB-7KQ4-M2`. Lookups accept any case, spacing, dashes and the `SB` prefix.
  """
  import Ecto.Query
  alias SosBharat.Accounts.User
  alias SosBharat.Repo

  @alphabet ~c"23456789ABCDEFGHJKMNPQRSTUVWXYZ"
  @length 6

  @doc "A fresh random code (not checked for uniqueness)."
  def random do
    for _ <- 1..@length, into: "", do: <<Enum.random(@alphabet)>>
  end

  @doc "A fresh code that no user has yet."
  def generate(attempts \\ 8)
  def generate(0), do: raise("could not generate a unique SOS ID")

  def generate(attempts) do
    code = random()

    if Repo.exists?(from u in User, where: u.sos_id == ^code),
      do: generate(attempts - 1),
      else: code
  end

  @doc "Stored form of any input: upper case, letters and digits only (nil when empty)."
  def normalize(nil), do: nil

  def normalize(code) when is_binary(code) do
    case code |> String.upcase() |> String.replace(~r/[^A-Z0-9]/, "") do
      "" -> nil
      n -> n
    end
  end

  def normalize(_), do: nil

  @doc "Stored codes an input may mean: as typed, and without a leading `SB` display prefix."
  def candidates(input) do
    case normalize(input) do
      nil -> []
      "SB" <> rest = n when byte_size(rest) >= 4 -> [rest, n]
      n -> [n]
    end
  end

  @doc "Display form: `SB-7KQ4-M2`."
  def format(nil), do: nil

  def format(code) do
    case String.split_at(code, 4) do
      {head, ""} -> "SB-" <> head
      {head, tail} -> "SB-" <> head <> "-" <> tail
    end
  end

  @doc "The active user with this SOS ID (any case/grouping), or nil."
  def lookup(input) do
    case candidates(input) do
      [] ->
        nil

      list ->
        found = Repo.all(from u in User, where: u.sos_id in ^list and u.status == "active")
        Enum.find_value(list, fn c -> Enum.find(found, &(&1.sos_id == c)) end)
    end
  end

  @doc "v2-compatible code for an imported user without `referralId`: base36 of 100000000 + id."
  def legacy_for(id), do: (100_000_000 + id) |> Integer.to_string(36) |> String.upcase()
end
