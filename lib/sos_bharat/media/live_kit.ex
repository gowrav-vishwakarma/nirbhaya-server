defmodule SosBharat.Media.LiveKit do
  @moduledoc """
  LiveKit access tokens (self-hosted LiveKit, Apache 2.0). A token is a JWT signed with the API
  secret (HS256): `iss` = API key, `sub` = participant identity, `video` = grants.
  SOS rooms are named `sos-<event id>`; LiveKit creates a room when the first participant joins.
  """

  def config, do: Application.fetch_env!(:sos_bharat, :livekit)

  def url, do: config()[:url]

  def sos_room(event_id), do: "sos-#{event_id}"

  @doc """
  Participant token. `role`: `:publisher` (person in danger: camera + mic) or `:viewer`
  (contacts/responders: subscribe, may talk back with the microphone) or `:observer`
  (admins: subscribe only, hidden). Tokens are scoped to one room and expire after
  `LIVEKIT_TOKEN_TTL_S` (default 2 h).
  """
  def participant_token(room, identity, name, role) do
    sources =
      case role do
        :publisher -> ["camera", "microphone"]
        :viewer -> ["microphone"]
        :observer -> []
      end

    grants = %{
      "roomJoin" => true,
      "room" => room,
      "canPublish" => sources != [],
      "canPublishSources" => sources,
      "canSubscribe" => true,
      "canPublishData" => true
    }

    sign(
      %{
        "sub" => to_string(identity),
        "name" => name || "",
        "video" => grants,
        "metadata" => Jason.encode!(%{role: role})
      }
      |> then(fn c -> if role == :observer, do: put_in(c, ["video", "hidden"], true), else: c end)
    )
  end

  @doc "Short-lived token for server API calls."
  def server_token(grants), do: sign(%{"video" => grants}, 120)

  defp sign(claims, ttl \\ nil) do
    cfg = config()
    now = System.system_time(:second)
    ttl = ttl || cfg[:token_ttl_s]

    claims =
      Map.merge(claims, %{
        "iss" => cfg[:api_key],
        "nbf" => now - 5,
        "iat" => now,
        "exp" => now + ttl,
        "jti" => Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)
      })

    {:ok, token, _} =
      Joken.encode_and_sign(claims, Joken.Signer.create("HS256", cfg[:api_secret]))

    token
  end

  def media_payload(room, token), do: %{livekit_url: url(), token: token, room: room}
end
