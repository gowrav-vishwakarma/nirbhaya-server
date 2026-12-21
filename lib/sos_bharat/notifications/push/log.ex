defmodule SosBharat.Notifications.Push.Log do
  @moduledoc "Dev push provider: logs instead of sending."
  @behaviour SosBharat.Notifications.Push.PushProvider
  require Logger

  @impl true
  def send(token, message) do
    Logger.info(
      "[push] to #{String.slice(token, 0, 12)}…: #{message.title} | #{message.body} #{inspect(message.data)}"
    )

    :ok
  end
end
