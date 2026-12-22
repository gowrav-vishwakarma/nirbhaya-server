defmodule SosBharat.Media.LiveKit.Twirp do
  @moduledoc """
  LiveKit server API over Twirp (JSON over HTTP) with Req, authorised by a short-lived admin
  JWT. No SDK needed.
  """
  @behaviour SosBharat.Media.LiveKit.RoomService
  alias SosBharat.Media.LiveKit

  @impl true
  def delete_room(room) do
    case call("livekit.RoomService/DeleteRoom", %{room: room}, %{
           "roomCreate" => true,
           "roomAdmin" => true,
           "room" => room
         }) do
      {:ok, _} -> :ok
      # Already gone (empty timeout) is fine.
      {:error, {:http, 404, _}} -> :ok
      error -> error
    end
  end

  @impl true
  def start_egress(room, filepath) do
    case SosBharat.Media.StorageSettings.current() do
      %{provider: "s3"} = s3 -> start_egress(room, filepath, s3)
      _ -> {:error, :recording_needs_s3_storage}
    end
  end

  defp start_egress(room, filepath, s3) do
    body = %{
      room_name: room,
      layout: "speaker",
      file_outputs: [
        %{
          file_type: "MP4",
          filepath: filepath,
          s3: %{
            access_key: s3[:access_key],
            secret: s3[:secret_key],
            region: s3[:region],
            endpoint: s3[:endpoint],
            bucket: s3[:bucket],
            force_path_style: true
          }
        }
      ]
    }

    with {:ok, %{"egress_id" => id}} <-
           call("livekit.Egress/StartRoomCompositeEgress", body, %{
             "roomRecord" => true,
             "room" => room
           }) do
      {:ok, id}
    end
  end

  @impl true
  def stop_egress(egress_id) do
    case call("livekit.Egress/StopEgress", %{egress_id: egress_id}, %{"roomRecord" => true}) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp call(method, body, grants) do
    cfg = LiveKit.config()
    token = LiveKit.server_token(grants)

    case Req.post("#{String.trim_trailing(cfg[:api_url], "/")}/twirp/#{method}",
           json: body,
           auth: {:bearer, token},
           retry: false,
           receive_timeout: 10_000
         ) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status, body: body}} -> {:error, {:http, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end
end
