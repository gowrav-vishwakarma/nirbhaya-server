defmodule SosBharatWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :sos_bharat

  # App realtime (user access token) and admin realtime (admin access token).
  socket "/socket", SosBharatWeb.UserSocket,
    websocket: [connect_info: [:peer_data, :x_headers], max_frame_size: 65_536, timeout: 60_000],
    longpoll: false

  socket "/admin-socket", SosBharatWeb.AdminSocket,
    websocket: [connect_info: [:peer_data, :x_headers], max_frame_size: 65_536, timeout: 60_000],
    longpoll: false

  if code_reloading? do
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :sos_bharat
  end

  plug Plug.RequestId
  plug SosBharatWeb.Plugs.RemoteIp
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]
  plug SosBharatWeb.Plugs.SecurityHeaders
  plug SosBharatWeb.Plugs.ProblemContentType
  plug SosBharatWeb.Plugs.Cors

  # JSON bodies are small; uploads go straight to storage with presigned URLs.
  plug Plug.Parsers,
    parsers: [:json],
    pass: ["*/*"],
    length: 1_000_000,
    json_decoder: Phoenix.json_library()

  plug Plug.Head
  plug SosBharatWeb.Router
end
