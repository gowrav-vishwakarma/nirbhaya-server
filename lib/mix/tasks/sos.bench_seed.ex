defmodule Mix.Tasks.Sos.BenchSeed do
  @shortdoc "Creates and fills the sosbharat_bench database (never dev/test) for mix sos.bench"
  @moduledoc """
  Creates the separate `sosbharat_bench` database (same server as dev), migrates it and inserts
  the volumes of docs/api.md §7.3: 50k users, 100k places, 5k shops, 200k items, 200k posts
  around five cities, plus SOS events/alerts, orders, referrals and activity days.

      mix sos.bench_seed [--reset]

  `--reset` drops and recreates the bench database first. Dev and test data are never touched.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: [reset: :boolean])
    Mix.Task.run("app.config")
    Mix.Task.run("compile")

    if opts[:reset] do
      config =
        :sos_bharat
        |> Application.get_env(SosBharat.Repo)
        |> Keyword.drop([:url])
        |> Keyword.put(:database, "sosbharat_bench")

      SosBharat.Repo.__adapter__().storage_down(config)
    end

    db = SosBharat.Bench.start!(create: true)
    Mix.shell().info("Migrating #{db}…")
    Ecto.Migrator.run(SosBharat.Repo, :up, all: true, log: false)

    [[n]] = SosBharat.Repo.query!("SELECT count(*) FROM users").rows

    if n > 0 do
      Mix.shell().info("#{db} already has #{n} users; use --reset to start over.")
    else
      counts = SosBharat.Bench.full()
      Mix.shell().info("Seeding #{inspect(counts)}…")
      {us, _} = :timer.tc(fn -> seed(counts) end)
      Mix.shell().info("Seeded in #{div(us, 1_000_000)} s.")
    end
  end

  defp seed(counts) do
    {:ok, :ok} =
      SosBharat.Repo.transaction(fn -> SosBharat.Bench.seed(counts) end, timeout: :infinity)

    SosBharat.Repo.query!("VACUUM ANALYZE", [], timeout: :infinity)
  end
end
