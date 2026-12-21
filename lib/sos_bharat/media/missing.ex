defmodule SosBharat.Media.Missing do
  @moduledoc """
  Storage keys known to be missing (found by a media migration, e.g. after the old bucket was
  deleted). `Storage.url/1` returns nil for them so apps show a placeholder. Kept in the
  `media_missing_keys` table and mirrored in ETS for a constant-time check on every URL.
  """
  use GenServer
  import Ecto.Query
  require Logger
  alias SosBharat.Repo

  @table :media_missing_keys

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, nil, {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state) do
    if Application.get_env(:sos_bharat, :load_missing_media, true), do: reload()
    {:noreply, state}
  end

  def missing?(key) when is_binary(key) do
    :ets.member(@table, key)
  rescue
    ArgumentError -> false
  end

  @doc "Records `keys` as missing; logs each key once (the first time it is recorded)."
  def mark(keys, profile) when is_list(keys) do
    now = DateTime.utc_now()

    {_n, inserted} =
      Repo.insert_all(
        "media_missing_keys",
        Enum.map(keys, &%{key: &1, profile: profile, detected_at: now}),
        on_conflict: :nothing,
        returning: [:key]
      )

    Enum.each(inserted, &Logger.warning("[media] missing in storage #{profile}: #{&1.key}"))
    :ets.insert(@table, Enum.map(keys, &{&1}))
    length(inserted)
  end

  @doc "Forgets `keys` (e.g. they were restored)."
  def unmark(keys) when is_list(keys) do
    Repo.delete_all(from m in "media_missing_keys", where: m.key in ^keys)
    Enum.each(keys, &:ets.delete(@table, &1))
    :ok
  end

  def count, do: Repo.aggregate(from(m in "media_missing_keys"), :count)

  def reload do
    keys = Repo.all(from m in "media_missing_keys", select: m.key)
    :ets.delete_all_objects(@table)
    :ets.insert(@table, Enum.map(keys, &{&1}))
    :ok
  rescue
    e ->
      Logger.warning("[media] could not load missing keys: #{Exception.message(e)}")
      :ok
  end
end
