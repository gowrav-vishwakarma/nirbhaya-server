defmodule Mix.Tasks.Sos.Bench do
  @shortdoc "Times the hot queries on sosbharat_bench and prints p50/p95 (ms)"
  @moduledoc """
  Runs each hot query (feed, nearby shops, search, SOS volunteer lookup, alerts, orders,
  leaderboard, neighbourhood stats, admin lists) `--runs` times (default 200) at random points
  around the seeded cities, through the same context functions the API uses, and prints p50
  and p95 in milliseconds. Needs `mix sos.bench_seed` first.

      mix sos.bench [--runs 200]
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: [runs: :integer])
    Mix.Task.run("app.config")
    Mix.Task.run("compile")
    db = SosBharat.Bench.start!()
    runs = opts[:runs] || 200

    [[users, items, posts]] =
      SosBharat.Repo.query!(
        "SELECT (SELECT count(*) FROM users), (SELECT count(*) FROM catalog_items), (SELECT count(*) FROM posts)"
      ).rows

    Mix.shell().info("#{db}: #{users} users, #{items} items, #{posts} posts; #{runs} runs each\n")
    Mix.shell().info(String.pad_trailing("query", 46) <> "   p50 ms    p95 ms")

    for {name, p50, p95} <- SosBharat.Bench.run(runs) do
      Mix.shell().info(
        String.pad_trailing(name, 46) <>
          String.pad_leading(:erlang.float_to_binary(p50 * 1.0, decimals: 1), 9) <>
          String.pad_leading(:erlang.float_to_binary(p95 * 1.0, decimals: 1), 10)
      )
    end
  end
end
