defmodule SosBharat.Safety.Workers.SosCloseRoom do
  @moduledoc "Closes the LiveKit room (and stops egress) when an SOS ends."
  use Oban.Worker, queue: :default, max_attempts: 5

  @impl true
  def perform(%Oban.Job{args: %{"sos_event_id" => id}}) do
    case SosBharat.Safety.Sos.close_room_now(id) do
      {:error, reason} -> {:error, reason}
      _ -> :ok
    end
  end
end
