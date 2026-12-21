defmodule SosBharat.RateLimit do
  @moduledoc "Fixed-window rate limiter in ETS (Hammer). No Redis; one node is enough for now."
  use Hammer, backend: :ets

  @doc """
  Checks a named limit from `config :sos_bharat, :rate_limits` for `key`.
  Returns `:ok` or `{:error, {:rate_limited, retry_after_ms}}`.
  """
  def check(name, key) do
    {limit, scale} = Keyword.fetch!(Application.fetch_env!(:sos_bharat, :rate_limits), name)

    if enabled?() do
      case hit("#{name}:#{key}", scale, limit) do
        {:allow, _} -> :ok
        {:deny, retry_ms} -> {:error, {:rate_limited, retry_ms}}
      end
    else
      :ok
    end
  end

  @doc "False only with RATE_LIMITS=off (dev/e2e; refused in prod). Also gates daily quotas."
  def enabled?, do: Application.get_env(:sos_bharat, :rate_limits_enabled, true)
end
