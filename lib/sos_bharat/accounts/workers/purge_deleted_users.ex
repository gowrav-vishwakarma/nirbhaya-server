defmodule SosBharat.Accounts.Workers.PurgeDeletedUsers do
  @moduledoc "Daily: deletes accounts whose deletion grace period is over (or one user now, from admin)."
  use Oban.Worker, queue: :maintenance, max_attempts: 3

  @impl true
  def perform(%Oban.Job{args: %{"user_id" => id}}), do: SosBharat.Accounts.purge_user(id)

  def perform(_job) do
    {:ok, _} = SosBharat.Accounts.purge_deleted_users()
    {:ok, _} = SosBharat.Accounts.purge_last_locations()
    :ok
  end
end
