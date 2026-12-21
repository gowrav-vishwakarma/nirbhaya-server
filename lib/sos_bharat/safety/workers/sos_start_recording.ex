defmodule SosBharat.Safety.Workers.SosStartRecording do
  @moduledoc "Starts a LiveKit Egress recording to S3 when the owner enabled `sos_record`."
  use Oban.Worker, queue: :default, max_attempts: 3

  @impl true
  def perform(%Oban.Job{args: %{"sos_event_id" => id}}),
    do: SosBharat.Safety.Sos.start_recording(id)
end
