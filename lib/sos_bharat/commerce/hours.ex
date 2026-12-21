defmodule SosBharat.Commerce.Hours do
  @moduledoc """
  Opening hours: `%{"mon" => [["09:00", "13:00"], ["16:00", "21:00"]], ...}` in Asia/Kolkata.
  An empty map means "always open". A day that is missing is closed. `"00:00"`-`"24:00"` is
  the whole day; a range may not cross midnight (split it instead).
  """

  @days ~w(mon tue wed thu fri sat sun)
  @ist_offset_s 19_800

  def days, do: @days

  @doc "Is the shop open at `at` (UTC)?"
  def open?(hours, at \\ DateTime.utc_now())
  def open?(hours, _at) when hours == %{} or is_nil(hours), do: true

  def open?(hours, %DateTime{} = at) do
    local = DateTime.add(at, @ist_offset_s)
    day = Enum.at(@days, Date.day_of_week(local) - 1)
    minute = local.hour * 60 + local.minute

    hours
    |> Map.get(day, [])
    |> Enum.any?(fn [from, to] -> minute >= to_min(from) and minute < to_min(to) end)
  end

  @doc "Validates the map; `{:ok, normalised}` or `{:error, message}`."
  def validate(nil), do: {:ok, %{}}

  def validate(hours) when is_map(hours) do
    if Enum.all?(hours, fn {day, ranges} -> day in @days and valid_ranges?(ranges) end),
      do: {:ok, Map.new(hours, fn {d, r} -> {d, Enum.sort_by(r, &to_min(hd(&1)))} end)},
      else: {:error, "use {mon..sun: [[\"HH:MM\", \"HH:MM\"], ...]} with up to 4 ranges a day"}
  end

  def validate(_), do: {:error, "must be an object"}

  defp valid_ranges?(ranges) when is_list(ranges) and length(ranges) <= 4 do
    Enum.all?(ranges, fn
      [from, to] when is_binary(from) and is_binary(to) ->
        valid_time?(from) and valid_time?(to) and to_min(from) < to_min(to)

      _ ->
        false
    end)
  end

  defp valid_ranges?(_), do: false

  defp valid_time?("24:00"), do: true

  defp valid_time?(<<h::binary-size(2), ":", m::binary-size(2)>>) do
    with {h, ""} <- Integer.parse(h), {m, ""} <- Integer.parse(m) do
      h in 0..23 and m in 0..59
    else
      _ -> false
    end
  end

  defp valid_time?(_), do: false

  defp to_min(<<h::binary-size(2), ":", m::binary-size(2)>>),
    do: String.to_integer(h) * 60 + String.to_integer(m)
end
