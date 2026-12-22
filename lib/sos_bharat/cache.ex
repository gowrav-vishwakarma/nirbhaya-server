defmodule SosBharat.Cache do
  @moduledoc """
  A tiny TTL cache in ETS for read-mostly values (config, trust stats, leaderboards).
  Disabled in tests (`config :sos_bharat, cache_enabled: false`).
  """
  use GenServer

  @table __MODULE__

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    :timer.send_interval(:timer.minutes(5), :sweep)
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    now = System.monotonic_time(:millisecond)
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:<, :"$1", now}], [true]}])
    {:noreply, state}
  end

  @doc "Returns the cached value for `key` or computes, stores and returns it."
  def fetch(key, ttl_ms, fun) do
    if enabled?(key) do
      now = System.monotonic_time(:millisecond)

      case :ets.lookup(@table, key) do
        [{^key, value, expires}] when expires > now ->
          value

        _ ->
          value = fun.()
          :ets.insert(@table, {key, value, now + ttl_ms})
          value
      end
    else
      fun.()
    end
  end

  # `cache_enabled` is true, false, or the list of keys to cache (the benchmark keeps the word list).
  defp enabled?(key) do
    case Application.get_env(:sos_bharat, :cache_enabled, true) do
      keys when is_list(keys) -> key in keys
      on? -> on?
    end
  end

  @doc "`{:ok, value}` or `:miss` (always `:miss` when the cache is disabled)."
  def get(key) do
    now = System.monotonic_time(:millisecond)

    with true <- enabled?(key),
         [{^key, value, expires}] when expires > now <- :ets.lookup(@table, key) do
      {:ok, value}
    else
      _ -> :miss
    end
  end

  @doc "Stores many `{key, value}` pairs with one TTL (no-op when the cache is disabled)."
  def put_many(pairs, ttl_ms) do
    if Application.get_env(:sos_bharat, :cache_enabled, true) == true do
      expires = System.monotonic_time(:millisecond) + ttl_ms
      :ets.insert(@table, Enum.map(pairs, fn {k, v} -> {k, v, expires} end))
    end

    :ok
  end

  def delete(key) do
    if :ets.whereis(@table) != :undefined, do: :ets.delete(@table, key)
    :ok
  end

  def clear do
    if :ets.whereis(@table) != :undefined, do: :ets.delete_all_objects(@table)
    :ok
  end
end
