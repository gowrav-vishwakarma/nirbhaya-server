defmodule SosBharat.Media.LiveKit.RoomService do
  @moduledoc "Server-side LiveKit API calls (room cleanup, egress). Mocked in tests."

  @callback delete_room(room :: String.t()) :: :ok | {:error, term()}
  @callback start_egress(room :: String.t(), filepath :: String.t()) ::
              {:ok, String.t()} | {:error, term()}
  @callback stop_egress(egress_id :: String.t()) :: :ok | {:error, term()}

  def impl, do: Application.fetch_env!(:sos_bharat, :room_service)
end
