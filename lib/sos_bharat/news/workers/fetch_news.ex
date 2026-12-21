defmodule SosBharat.News.Workers.FetchNews do
  @moduledoc "Imports news from the configured sources (cron: RSS hourly, mediastack every 6 h)."
  use Oban.Worker, queue: :news, max_attempts: 3, unique: [period: 300]

  @impl true
  def perform(%Oban.Job{args: args}) do
    {:ok, _count} = SosBharat.News.fetch(args["kind"])
    :ok
  end
end
