defmodule SosBharat.Repo do
  use Ecto.Repo,
    otp_app: :sos_bharat,
    adapter: Ecto.Adapters.Postgres

  # Session settings for every connection (set here, not in config, so every environment and
  # the bench get them):
  # * typo tolerance for search (`q <% title_norm`, docs/api.md §7.2): "masla" matches "masala";
  # * JIT off: short OLTP queries lose 100+ ms compiling plans they run once.
  # * no parallel workers: these queries are short, and on a 2-core server each one would take
  #   both cores from everybody else.
  @parameters [
    "pg_trgm.word_similarity_threshold": "0.5",
    jit: "off",
    max_parallel_workers_per_gather: "0"
  ]

  @impl true
  def init(_type, config),
    do: {:ok, Keyword.update(config, :parameters, @parameters, &Keyword.merge(@parameters, &1))}
end
