defmodule SosBharat.Safety.Workers.SosAutoResolve do
  @moduledoc "Cron: resolves SOS events left open too long and purges old location trails."
  use Oban.Worker, queue: :maintenance, max_attempts: 3

  @impl true
  def perform(_job) do
    SosBharat.Safety.Sos.auto_resolve_stale()
    SosBharat.Safety.Sos.purge_old_locations()
    :ok
  end
end
