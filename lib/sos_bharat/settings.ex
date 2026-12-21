defmodule SosBharat.Settings do
  @moduledoc """
  Reads runtime settings: `system_config` row first, then application env, then the default.
  Values are cached for 30 s.
  """
  alias SosBharat.{Cache, Repo, SystemConfig}

  @ttl :timer.seconds(30)

  def get(key, default \\ nil) when is_binary(key) do
    Cache.fetch({:setting, key}, @ttl, fn ->
      case Repo.get(SystemConfig, key) do
        %SystemConfig{value: value} when not is_nil(value) -> value
        _ -> :missing
      end
    end)
    |> case do
      :missing -> default
      value -> value
    end
  end

  def put(key, value) do
    result =
      %SystemConfig{key: key}
      |> SystemConfig.changeset(%{value: value})
      |> Repo.insert(
        on_conflict: [set: [value: value, updated_at: DateTime.utc_now()]],
        conflict_target: :key
      )

    Cache.delete({:setting, key})
    result
  end

  def all, do: Repo.all(SystemConfig)

  @doc "SOS timing and radius, overridable from system_config (`sos.cancel_seconds`, ...)."
  def sos(name) when name in [:cancel_seconds, :volunteer_delay_seconds, :nearby_radius_m] do
    default = Application.fetch_env!(:sos_bharat, :sos) |> Keyword.fetch!(name)

    case get("sos.#{name}", default) do
      n when is_integer(n) and n >= 0 -> n
      _ -> default
    end
  end

  def public(name), do: Application.fetch_env!(:sos_bharat, :public) |> Keyword.get(name)
end
