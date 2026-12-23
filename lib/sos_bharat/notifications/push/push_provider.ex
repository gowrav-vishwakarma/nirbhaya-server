defmodule SosBharat.Notifications.Push.PushProvider do
  @moduledoc """
  Sends one push message to one device token. Implementations: `Fcm` (FCM HTTP v1, Android,
  iOS via APNs and web) and `Log` (dev). Selected with `PUSH_PROVIDER`.

  A message is `%{title, body, data: %{String.t() => String.t()}, sos: :siren | :quiet | nil}`. SOS messages
  are high priority, sound `sosalert`, Android channel `sosalertchannel`.
  """

  @type message :: %{title: String.t(), body: String.t(), data: map(), sos: :siren | :quiet | nil}

  @callback send(token :: String.t(), message()) ::
              :ok | {:error, :invalid_token} | {:error, term()}

  def impl, do: Application.fetch_env!(:sos_bharat, :push_provider)
end
