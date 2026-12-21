defmodule SosBharat.Care.Workers.CheckinTick do
  @moduledoc "Cron, every minute: daily check-in reminders and missed-check-in alerts (§9.4)."
  use Oban.Worker, queue: :default, max_attempts: 1, unique: [period: 50]

  @impl true
  def perform(_job), do: SosBharat.Care.Checkins.tick()
end
