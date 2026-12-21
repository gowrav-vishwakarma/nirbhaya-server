defmodule SosBharatWeb.HealthController do
  use SosBharatWeb, :controller

  def live(conn, _), do: json(conn, %{status: "ok"})

  def ready(conn, _) do
    db =
      try do
        SosBharat.Repo.query!("SELECT 1")
        :ok
      rescue
        _ -> :error
      end

    oban = if Oban.config() && Process.whereis(Oban.Registry), do: :ok, else: :error

    if db == :ok and oban == :ok,
      do: json(conn, %{status: "ok", db: "ok", jobs: "ok"}),
      else: conn |> put_status(503) |> json(%{status: "unavailable", db: db, jobs: oban})
  end
end
