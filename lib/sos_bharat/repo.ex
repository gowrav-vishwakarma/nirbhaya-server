defmodule SosBharat.Repo do
  use Ecto.Repo,
    otp_app: :sos_bharat,
    adapter: Ecto.Adapters.Postgres

  # Session settings for every connection (set here, not in config, so every environment and
  # the bench get them):
  # * typo tolerance for search (`q <% title_norm`, docs/api.md §7.2): "masla" matches "masala";
  # * JIT off: short OLTP queries lose 100+ ms compiling plans they run once.
  @parameters ["pg_trgm.word_similarity_threshold": "0.5", jit: "off"]

  @impl true
  def init(_type, config),
    do: {:ok, Keyword.update(config, :parameters, @parameters, &Keyword.merge(@parameters, &1))}
end
