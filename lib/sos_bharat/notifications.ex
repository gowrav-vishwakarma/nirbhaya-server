defmodule SosBharat.Notifications do
  @moduledoc """
  Delivers notifications: realtime events on the `user:<id>` channel and push messages via
  Oban (`PushWorker`, one job per recipient, never in the request).

  Push data always has `type` (`sos_alert|sos_update|contact_request|post_activity|order|news|call`)
  and `route` (deep link for the app).
  """
  alias SosBharat.Notifications.Workers.PushWorker

  @doc """
  Queues a push to each user. `opts`: `:sos`, for urgent messages, is `:siren` (someone must go and
  help: the loud SOS sound) or `:quiet` (to the person in danger: shown at once, without any
  sound, which could give them away);
  `:channel` (Android channel id with the default sound and high priority, e.g. `"orders"`).
  """
  def push(user_ids, title, body, data, opts \\ []) do
    sos = Keyword.get(opts, :sos)
    channel = Keyword.get(opts, :channel)

    user_ids
    |> List.wrap()
    |> Enum.uniq()
    |> Enum.map(fn id ->
      PushWorker.new(
        %{
          "user_id" => id,
          "title" => title,
          "body" => body,
          "data" => data,
          "sos" => sos,
          "channel" => channel
        },
        priority: if(sos, do: 0, else: 2)
      )
    end)
    |> Oban.insert_all()

    :ok
  end

  @doc "Sends a realtime event to a user's personal channel."
  def broadcast(user_id, event, payload) do
    SosBharatWeb.Endpoint.broadcast("user:#{user_id}", event, payload)
  end
end
