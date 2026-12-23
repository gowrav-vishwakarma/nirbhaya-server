defmodule SosBharat.Notifications.Workers.PushWorker do
  @moduledoc "Sends one push message to every device of one user. Invalid tokens are removed."
  use Oban.Worker, queue: :push, max_attempts: 5

  import Ecto.Query
  alias SosBharat.Accounts.Device
  alias SosBharat.Notifications.Push.PushProvider
  alias SosBharat.Repo

  @impl true
  def perform(%Oban.Job{args: %{"user_id" => user_id} = args}) do
    message = %{
      title: args["title"],
      body: args["body"],
      data: args["data"] || %{},
      sos: %{"siren" => :siren, "quiet" => :quiet}[args["sos"]],
      channel: args["channel"]
    }

    devices =
      Repo.all(from d in Device, where: d.user_id == ^user_id and not is_nil(d.push_token))

    results =
      Enum.map(devices, fn device ->
        case PushProvider.impl().send(device.push_token, message) do
          :ok ->
            :ok

          {:error, :invalid_token} ->
            from(d in Device, where: d.id == ^device.id and d.push_token == ^device.push_token)
            |> Repo.update_all(set: [push_token: nil])

            :ok

          {:error, reason} ->
            {:error, reason}
        end
      end)

    # Retry only when every device failed for a transient reason.
    if results != [] and Enum.all?(results, &match?({:error, _}, &1)),
      do: {:error, :all_failed},
      else: :ok
  end
end
