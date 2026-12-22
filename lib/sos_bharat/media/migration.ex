defmodule SosBharat.Media.Migration do
  @moduledoc """
  Moves media to another storage profile without losing anything: copies every key the
  database references from the active profile to `to`, then switches to it. Keys missing at the
  source are recorded (`SosBharat.Media.Missing`) and served as null. If any copy fails for
  another reason, nothing is switched and the job can be re-run (copies are idempotent).

  Run by `mix sos.media.migrate --to <profile>` or the admin's "Migrate" button
  (`SosBharat.Media.Workers.MediaMigrate`). Progress is in system_config `storage.migration`.
  """
  require Logger
  alias SosBharat.{AuditLog, Repo}
  alias SosBharat.Media.{Missing, Storage, StorageSettings}

  @progress_every 50
  @stale_s 600

  # Every column that holds a storage key (absolute URLs are external and skipped).
  @keys_sql """
  SELECT DISTINCT k FROM (
    SELECT avatar_key AS k FROM users
    UNION ALL SELECT logo_key FROM shops
    UNION ALL SELECT cover_key FROM shops
    UNION ALL SELECT unnest(media_keys) FROM posts
    UNION ALL SELECT video_url FROM posts
    UNION ALL SELECT unnest(image_keys) FROM catalog_items
    UNION ALL SELECT recording_key FROM sos_events
    UNION ALL SELECT image_url FROM news
  ) s
  WHERE k IS NOT NULL AND k <> '' AND k !~ '^https?://'
  ORDER BY k
  """

  @doc "Every storage key referenced by the database."
  def referenced_keys, do: Repo.query!(@keys_sql, [], timeout: :infinity).rows |> Enum.map(&hd/1)

  @doc "Checks that a migration to `to` can start: `{:ok, from, to}` profiles or an error."
  def check(to_name) do
    from = StorageSettings.current()

    cond do
      running?() ->
        {:error, {:conflict, "migration_running", "A media migration is already running."}}

      is_nil(StorageSettings.profile(to_name)) ->
        {:error, {:validation, %{to: ["is not a storage profile"]}}}

      to_name == from.name ->
        {:error, {:validation, %{to: ["is already the active profile"]}}}

      true ->
        {:ok, from, StorageSettings.profile(to_name)}
    end
  end

  @doc "Running, and heard from lately: one cut off by a restart doesn't block the next."
  def running? do
    with %{"status" => "running", "updated_at" => at} <- StorageSettings.migration(),
         {:ok, at, _} <- DateTime.from_iso8601(to_string(at)) do
      DateTime.diff(DateTime.utc_now(), at) < @stale_s
    else
      _ -> false
    end
  end

  @doc "Marks a migration as queued (so a second one is refused) and returns its state."
  def queue(from, to, actor) do
    state = %{
      "status" => "running",
      "from" => from.name,
      "to" => to.name,
      "total" => nil,
      "copied" => 0,
      "missing" => 0,
      "failed" => 0,
      "started_at" => DateTime.utc_now(),
      "finished_at" => nil,
      "error" => nil
    }

    save(state)
    AuditLog.record(actor, "storage.migration_started", nil, %{from: from.name, to: to.name})
    state
  end

  @doc "Copies everything from the active profile to `to_name` and switches. Returns the final state."
  def run(to_name, actor \\ :system) do
    with {:ok, from, to} <- check_for_run(to_name) do
      state = StorageSettings.migration() || queue(from, to, actor)
      {state, missing} = copy_all(state, from, to, [])
      if missing != [], do: Missing.mark(missing, from.name)
      finish(state, from, to, actor)
    end
  end

  # Again until nothing is new: photos posted while copying must not be left behind.
  defp copy_all(state, from, to, done, missing \\ []) do
    case referenced_keys() -- done do
      [] ->
        {state, missing}

      keys ->
        state = save(%{state | "total" => (state["total"] || 0) + length(keys)})
        {state, missing} = copy_keys(keys, state, missing, from, to)
        copy_all(state, from, to, keys ++ done, missing)
    end
  end

  defp copy_keys(keys, state, missing, from, to) do
    src = Storage.impl_for(from)
    dst = Storage.impl_for(to)

    keys
    |> Enum.with_index(1)
    |> Enum.reduce({state, missing}, fn {key, i}, {st, missing} ->
      {st, missing} =
        case copy(src, dst, from, to, key) do
          :ok -> {Map.update!(st, "copied", &(&1 + 1)), missing}
          :missing -> {Map.update!(st, "missing", &(&1 + 1)), [key | missing]}
          {:error, _} -> {Map.update!(st, "failed", &(&1 + 1)), missing}
        end

      if rem(i, @progress_every) == 0, do: {save(st), missing}, else: {st, missing}
    end)
  end

  defp check_for_run(to_name) do
    # The queued state (from the admin button) is "running" already.
    case check(to_name) do
      {:error, {:conflict, _, _}} ->
        {:ok, StorageSettings.current(), StorageSettings.profile(to_name)}

      other ->
        other
    end
    |> case do
      {:ok, _from, nil} -> {:error, {:validation, %{to: ["is not a storage profile"]}}}
      other -> other
    end
  end

  defp copy(src, dst, from, to, key) do
    case src.get_object(from, key) do
      {:ok, body, ct} ->
        case dst.put_object(to, key, body, ct) do
          :ok ->
            :ok

          {:error, reason} = e ->
            Logger.error("[media] copy failed for #{key}: #{inspect(reason)}")
            e
        end

      {:error, :not_found} ->
        :missing

      {:error, reason} = e ->
        Logger.error("[media] read failed for #{key}: #{inspect(reason)}")
        e
    end
  end

  defp finish(%{"failed" => 0} = state, from, to, actor) do
    StorageSettings.activate(to.name)

    AuditLog.record(actor, "storage.switched", nil, %{
      from: from.name,
      to: to.name,
      missing: state["missing"]
    })

    {:ok, save(%{state | "status" => "done", "finished_at" => DateTime.utc_now()})}
  end

  defp finish(state, _from, _to, _actor) do
    msg =
      "#{state["failed"]} objects could not be copied; storage was not switched. Run it again."

    {:ok,
     save(%{state | "status" => "failed", "error" => msg, "finished_at" => DateTime.utc_now()})}
  end

  defp save(state) do
    StorageSettings.put_migration(Map.put(state, "updated_at", DateTime.utc_now()))
    state
  end
end

defmodule SosBharat.Media.Workers.MediaMigrate do
  @moduledoc "Runs a media migration started from admin (System → Storage → Migrate)."
  use Oban.Worker, queue: :maintenance, max_attempts: 1

  @impl true
  def perform(%Oban.Job{args: %{"to" => to} = args}) do
    actor = if args["admin_id"], do: {:admin, args["admin_id"]}, else: :system

    case SosBharat.Media.Migration.run(to, actor) do
      {:ok, _state} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
