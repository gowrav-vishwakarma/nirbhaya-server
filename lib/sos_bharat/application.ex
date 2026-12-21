defmodule SosBharat.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      SosBharatWeb.Telemetry,
      SosBharat.Repo,
      {DNSCluster, query: Application.get_env(:sos_bharat, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: SosBharat.PubSub},
      SosBharat.Cache,
      SosBharat.Media.Missing,
      {SosBharat.RateLimit, clean_period: :timer.minutes(5)},
      {Oban, Application.fetch_env!(:sos_bharat, Oban)},
      SosBharatWeb.Presence,
      SosBharatWeb.Endpoint
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: SosBharat.Supervisor)
  end

  @impl true
  def config_change(changed, _new, removed) do
    SosBharatWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
