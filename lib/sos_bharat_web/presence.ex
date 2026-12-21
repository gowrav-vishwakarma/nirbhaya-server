defmodule SosBharatWeb.Presence do
  @moduledoc "Who is watching an SOS (`sos:<id>`)."
  use Phoenix.Presence, otp_app: :sos_bharat, pubsub_server: SosBharat.PubSub
end
