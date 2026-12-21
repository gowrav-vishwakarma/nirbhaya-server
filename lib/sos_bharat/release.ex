defmodule SosBharat.Release do
  @moduledoc """
  Release tasks (no Mix in a release):

      bin/sos_bharat eval "SosBharat.Release.migrate()"
      bin/sos_bharat eval "SosBharat.Release.seed()"
      bin/sos_bharat eval 'SosBharat.Release.create_admin("ops@example.com", "Ops")'
  """
  @app :sos_bharat

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc "Runs priv/repo/seeds.exs (point rules, config defaults, admin roles; demo data only in dev)."
  # sobelow_skip ["RCE.CodeModule"]
  def seed do
    load_app()

    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn _ ->
          Code.eval_file(Path.join(:code.priv_dir(@app), "repo/seeds.exs"))
        end)
    end
  end

  @doc "Creates a super admin and prints a one-time setup link (the admin sets their own password)."
  def create_admin(email, name) do
    {:ok, _} = Application.ensure_all_started(@app)
    {:ok, admin, link} = SosBharat.Admin.bootstrap_admin(email, name)
    IO.puts("Admin #{admin.email} created. Setup link (valid 72 h):\n#{link}")
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.ensure_all_started(:ssl)
    Application.load(@app)
  end
end
