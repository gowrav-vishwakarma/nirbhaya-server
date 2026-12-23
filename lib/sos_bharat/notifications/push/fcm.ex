defmodule SosBharat.Notifications.Push.Fcm do
  @moduledoc """
  FCM HTTP v1. The OAuth access token comes from a service-account JWT (RS256, Joken) exchanged
  at Google's token endpoint and cached until shortly before it expires. Env:
  FIREBASE_PROJECT_ID, FIREBASE_CLIENT_EMAIL, FIREBASE_PRIVATE_KEY.
  """
  @behaviour SosBharat.Notifications.Push.PushProvider
  require Logger

  @token_url "https://oauth2.googleapis.com/token"
  @scope "https://www.googleapis.com/auth/firebase.messaging"
  @cache_key {__MODULE__, :access_token}

  defp config, do: Application.fetch_env!(:sos_bharat, __MODULE__)

  @impl true
  def send(token, message) do
    cfg = config()

    if cfg[:muted] do
      :ok
    else
      with {:ok, access} <- access_token(cfg) do
        url = "https://fcm.googleapis.com/v1/projects/#{cfg[:project_id]}/messages:send"

        Req.post(url,
          json: %{message: build(token, message)},
          auth: {:bearer, access},
          retry: false,
          receive_timeout: 10_000
        )
        |> handle()
      end
    end
  end

  # The channels are made by the app (lib/core/push/push_service.dart). On Android 8+ they decide
  # the sound; the rest is for older phones.
  defp android(:siren, _channel) do
    %{
      priority: "HIGH",
      notification: %{
        sound: "sosalert",
        channel_id: "sos_siren",
        visibility: "PUBLIC",
        notification_priority: "PRIORITY_MAX",
        default_vibrate_timings: false,
        vibrate_timings: ["0s", "0.8s", "0.4s", "0.8s", "0.4s", "0.8s"]
      }
    }
  end

  defp android(:quiet, _channel) do
    %{
      priority: "HIGH",
      notification: %{
        channel_id: "sos_quiet",
        visibility: "PUBLIC",
        notification_priority: "PRIORITY_HIGH"
      }
    }
  end

  # A named channel (e.g. `orders` for new orders) plays the default sound at high priority.
  defp android(nil, channel) when is_binary(channel),
    do: %{priority: "HIGH", notification: %{channel_id: channel, sound: "default"}}

  defp android(nil, _),
    do: %{priority: "NORMAL", notification: %{channel_id: "fcm_default_channel"}}

  @doc false
  def build(token, %{title: title, body: body, data: data, sos: sos} = message) do
    channel = Map.get(message, :channel)
    data = Map.new(data, fn {k, v} -> {to_string(k), to_string(v)} end)
    # For the browser, and for the phone app while it is open: they show the message themselves.
    data = if sos, do: Map.put(data, "alarm", to_string(sos)), else: data

    android = android(sos, channel)

    apns =
      if sos do
        %{
          headers: %{"apns-priority" => "10"},
          payload: %{
            aps:
              %{
                category: "SOS_CATEGORY",
                "thread-id": data["sos_event_id"] || "sos",
                "interruption-level": "time-sensitive"
              }
              |> then(&if(sos == :siren, do: Map.put(&1, :sound, "sosalert.caf"), else: &1))
          }
        }
      else
        %{headers: %{"apns-priority" => "5"}, payload: %{aps: %{sound: "default"}}}
      end

    %{
      token: token,
      notification: %{title: title, body: body},
      data: Map.put(data, "click_action", "FLUTTER_NOTIFICATION_CLICK"),
      android: android,
      apns: apns,
      webpush: %{headers: %{Urgency: if(sos, do: "high", else: "normal")}}
    }
  end

  defp handle({:ok, %Req.Response{status: 200}}), do: :ok

  defp handle({:ok, %Req.Response{status: status, body: body}}) do
    code =
      get_in(body, ["error", "details"])
      |> List.wrap()
      |> Enum.find_value(&(is_map(&1) && &1["errorCode"]))

    cond do
      status == 404 or code in ["UNREGISTERED", "SENDER_ID_MISMATCH"] ->
        {:error, :invalid_token}

      status == 400 and code == "INVALID_ARGUMENT" ->
        {:error, :invalid_token}

      status == 401 ->
        :persistent_term.erase(@cache_key)
        {:error, :unauthorized}

      true ->
        Logger.warning("[fcm] HTTP #{status} #{inspect(code)}")
        {:error, {:http, status}}
    end
  end

  defp handle({:error, reason}), do: {:error, reason}

  defp access_token(cfg) do
    now = System.system_time(:second)

    case :persistent_term.get(@cache_key, nil) do
      {token, exp} when exp > now + 60 ->
        {:ok, token}

      _ ->
        fetch_access_token(cfg, now)
    end
  end

  defp fetch_access_token(cfg, now) do
    signer = Joken.Signer.create("RS256", %{"pem" => cfg[:private_key]})

    claims = %{
      "iss" => cfg[:client_email],
      "scope" => @scope,
      "aud" => @token_url,
      "iat" => now,
      "exp" => now + 3600
    }

    with {:ok, jwt, _} <- Joken.encode_and_sign(claims, signer),
         {:ok, %Req.Response{status: 200, body: %{"access_token" => token} = body}} <-
           Req.post(@token_url,
             form: [grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: jwt],
             retry: false
           ) do
      :persistent_term.put(@cache_key, {token, now + (body["expires_in"] || 3600)})
      {:ok, token}
    else
      error ->
        Logger.error("[fcm] could not get an access token: #{inspect(error, limit: 3)}")
        {:error, :no_access_token}
    end
  end
end
