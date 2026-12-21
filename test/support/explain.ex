defmodule SosBharat.Explain do
  @moduledoc """
  EXPLAIN helper for the performance tests (docs/api.md §7.3). Runs `EXPLAIN (FORMAT JSON)` on
  raw SQL or an Ecto query and returns every plan node as `%{type, relation, index}`.

  `with_seqscan_off/1` runs a function with `enable_seqscan = off`, which tells the planner to
  use an index whenever one can answer the query: on tiny test tables a sequential scan is often
  the right choice, so this checks that a usable index *exists* for the query shape, and which
  one the planner would take.
  """
  alias SosBharat.Repo

  def nodes(sql, params) when is_binary(sql) do
    %{rows: [[plan]]} = Repo.query!("EXPLAIN (FORMAT JSON) " <> sql, params)
    plan = if is_binary(plan), do: Jason.decode!(plan), else: plan
    plan |> hd() |> Map.fetch!("Plan") |> flatten()
  end

  def nodes(%Ecto.Query{} = query), do: nodes_for(:all, query)

  def nodes_for(kind, query) do
    {sql, params} = Ecto.Adapters.SQL.to_sql(kind, Repo, query)
    nodes(sql, params)
  end

  def with_seqscan_off(fun) do
    Repo.query!("SET enable_seqscan = off")

    try do
      fun.()
    after
      Repo.query!("RESET enable_seqscan")
    end
  end

  def seq_scans(nodes, tables) do
    for %{type: "Seq Scan", relation: r} <- nodes, r in tables, do: r
  end

  def indexes(nodes), do: nodes |> Enum.map(& &1.index) |> Enum.reject(&is_nil/1) |> Enum.uniq()

  defp flatten(node) do
    me = %{
      type: node["Node Type"],
      relation: node["Relation Name"],
      index: node["Index Name"]
    }

    [me | Enum.flat_map(node["Plans"] || [], &flatten/1)]
  end
end
