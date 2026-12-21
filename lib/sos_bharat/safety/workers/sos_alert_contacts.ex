defmodule SosBharat.Safety.Workers.SosAlertContacts do
  @moduledoc "Step 2 of the SOS lifecycle: at `alert_at`, alert the emergency contacts."
  use Oban.Worker,
    queue: :sos,
    max_attempts: 10,
    unique: [keys: [:sos_event_id], period: :infinity]

  @impl true
  def perform(%Oban.Job{args: %{"sos_event_id" => id}}) do
    SosBharat.Safety.Sos.alert_contacts(id)
    :ok
  end
end
