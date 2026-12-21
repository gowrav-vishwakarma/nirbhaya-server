defmodule SosBharat.Safety.Workers.SosEscalate do
  @moduledoc "Step 3: alert nearby volunteers (level 2), then a wider radius (level 3)."
  use Oban.Worker,
    queue: :sos,
    max_attempts: 200,
    unique: [keys: [:sos_event_id, :level], period: :infinity]

  @impl true
  def perform(%Oban.Job{args: %{"sos_event_id" => id, "level" => level}}),
    do: SosBharat.Safety.Sos.auto_escalate(id, level)
end
