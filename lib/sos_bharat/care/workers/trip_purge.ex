defmodule SosBharat.Care.Workers.TripPurge do
  @moduledoc "Daily: deletes ended trips after 7 days, except those that became an SOS (§9.5)."
  use Oban.Worker, queue: :default, max_attempts: 3

  @impl Oban.Worker
  def perform(_job) do
    {:ok, _n} = SosBharat.Care.Trips.purge()
    :ok
  end
end
