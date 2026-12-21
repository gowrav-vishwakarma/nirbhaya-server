defmodule SosBharat.Clock do
  @moduledoc "Time helpers. Daily limits and activity days use the Asia/Kolkata day (UTC+05:30, no DST)."

  @ist_offset_s 19_800

  def now, do: DateTime.utc_now()

  @spec today_ist(DateTime.t()) :: Date.t()
  def today_ist(at \\ DateTime.utc_now()),
    do: at |> DateTime.add(@ist_offset_s) |> DateTime.to_date()

  @doc "Start of the given IST day, in UTC."
  def ist_day_start_utc(%Date{} = day) do
    day |> DateTime.new!(~T[00:00:00], "Etc/UTC") |> DateTime.add(-@ist_offset_s)
  end
end
