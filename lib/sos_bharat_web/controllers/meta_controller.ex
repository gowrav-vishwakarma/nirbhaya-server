defmodule SosBharatWeb.MetaController do
  @moduledoc "Public config, business categories, pincode search, trust stats."
  use SosBharatWeb, :controller
  alias SosBharat.Settings

  # The API's contract, kept in the repo and checked by every controller test
  # (test/support/api_contract.ex).
  @openapi_file "priv/openapi.json"
  @external_resource @openapi_file
  @openapi File.read!(@openapi_file)

  def openapi(conn, _),
    do: conn |> put_resp_content_type("application/json") |> send_resp(200, @openapi)

  def config(conn, params) do
    tester? = params["device_uid"] in (Settings.public(:tester_device_ids) || [])

    version = %{
      latest: Settings.get("app.version.latest", "3.0.0"),
      minimum: Settings.get("app.version.minimum", "3.0.0"),
      force_update: Settings.get("app.version.force_update", false) or tester?,
      store_urls:
        Settings.get("app.version.store_urls", %{
          "android" => "https://play.google.com/store/apps/details?id=com.xavoc.shoutout",
          "ios" => "https://apps.apple.com/app/id6738719612"
        })
    }

    features =
      Settings.all()
      |> Enum.filter(&String.starts_with?(&1.key, "features."))
      |> Map.new(&{String.replace_prefix(&1.key, "features.", ""), &1.value})

    data = %{
      sos: %{
        cancel_seconds: Settings.sos(:cancel_seconds),
        volunteer_delay_seconds: Settings.sos(:volunteer_delay_seconds),
        nearby_radius_m: Settings.sos(:nearby_radius_m)
      },
      environment: Settings.public(:environment),
      socket_url: socket_url(),
      # The admin console's socket (AdminSocket), next to the app socket.
      admin_socket_url:
        String.replace_suffix(socket_url(), "/socket/websocket", "/admin-socket/websocket"),
      media: %{
        livekit_url: SosBharat.Media.LiveKit.url(),
        cdn_url: SosBharat.Media.StorageSettings.current().cdn_url
      },
      maps: %{
        tile_url: Settings.get("maps.tile_url", Settings.public(:map_tile_url)),
        attribution: Settings.get("maps.attribution", Settings.public(:map_attribution))
      },
      # Kept for v3.0 clients; same as media.cdn_url (the active storage profile, §3a).
      media_cdn_url: SosBharat.Media.StorageSettings.current().cdn_url,
      ice: ice(),
      web_push: %{
        vapid_public_key:
          Settings.get("web_push.vapid_public_key", Settings.public(:web_push_vapid_key)),
        firebase_web: Settings.get("web_push.firebase_web", Settings.public(:web_push_firebase))
      },
      features: features,
      version: version
    }

    # server_time is left out of the ETag so the cache stays useful.
    etag_json(conn, data, 60, %{server_time: DateTime.utc_now()})
  end

  # wss://<public host>/socket/websocket unless SOCKET_URL or system_config `realtime.socket_url`
  # says otherwise.
  defp socket_url do
    Settings.get("realtime.socket_url") || Settings.public(:socket_url) ||
      (Settings.public(:url) || "")
      |> String.replace_prefix("https://", "wss://")
      |> String.replace_prefix("http://", "ws://")
      |> Kernel.<>("/socket/websocket")
  end

  # Server addresses only; TURN credentials are per user from GET /calls/ice.
  defp ice do
    calls = Application.get_env(:sos_bharat, :calls, [])

    %{
      stun_urls: calls[:stun_urls] || [],
      turn_urls: calls[:ice_urls] || [],
      credentials_path: "/api/v1/calls/ice"
    }
  end

  def business_categories(conn, _),
    do: etag_json(conn, %{data: SosBharat.Catalog.business_categories()}, 3600)

  def places_search(conn, %{"q" => q})
      when is_binary(q) and byte_size(q) >= 2 and byte_size(q) <= 60,
      do: json(conn, %{data: SosBharat.Pincode.search(q)})

  def places_search(_conn, _), do: {:error, {:validation, %{q: ["must be 2-60 characters"]}}}

  @doc "Districts of a state (any capitalisation) for the profile's city picker. Unknown state: []."
  def districts(conn, %{"state" => state}) when is_binary(state) do
    state = SosBharat.Accounts.User.canonical_state(state)
    etag_json(conn, %{data: SosBharat.Geo.Districts.for_state(state)}, 86_400)
  end

  def districts(_conn, _), do: {:error, {:validation, %{state: ["is required"]}}}

  def trust(conn, _), do: etag_json(conn, SosBharat.Safety.trust_stats(), 300)
end
