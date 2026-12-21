defmodule SosBharat.Accounts.Workers.CleanupOtps do
  @moduledoc "Daily: removes old OTP challenges and expired refresh tokens."
  use Oban.Worker, queue: :maintenance, max_attempts: 3
  import Ecto.Query
  alias SosBharat.Repo

  @impl true
  def perform(_job) do
    day_ago = DateTime.add(DateTime.utc_now(), -86_400)
    now = DateTime.utc_now()
    Repo.delete_all(from c in SosBharat.Accounts.OtpChallenge, where: c.inserted_at < ^day_ago)
    Repo.delete_all(from t in SosBharat.Accounts.RefreshToken, where: t.expires_at < ^now)
    Repo.delete_all(from t in SosBharat.Admin.RefreshToken, where: t.expires_at < ^now)
    :ok
  end
end
