defmodule SosBharat.Care.Workers.TripTick do
  @moduledoc "Every minute: safe-trip \"Are you OK?\" questions and contact alerts (§9.5)."
  use Oban.Worker, queue: :default, max_attempts: 1, unique: [period: 50]

  @impl Oban.Worker
  def perform(_job), do: SosBharat.Care.Trips.tick()
end
