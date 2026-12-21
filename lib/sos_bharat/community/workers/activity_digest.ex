defmodule SosBharat.Community.Workers.ActivityDigest do
  @moduledoc "Every 6 h (IST 06/12/18/00): like/comment digest push to post authors."
  use Oban.Worker, queue: :maintenance, max_attempts: 3

  @impl true
  def perform(%Oban.Job{scheduled_at: at}) do
    since = DateTime.add(at || DateTime.utc_now(), -6 * 3600)
    SosBharat.Community.activity_digest(since)
    :ok
  end
end
