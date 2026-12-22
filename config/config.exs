# General application configuration. Secrets and anything deployment-specific live in
# config/runtime.exs (read from environment variables); see .env.example.
import Config

config :sos_bharat,
  ecto_repos: [SosBharat.Repo],
  generators: [timestamp_type: :utc_datetime_usec]

config :sos_bharat, SosBharat.Repo,
  types: SosBharat.PostgresTypes,
  migration_timestamps: [type: :utc_datetime_usec]

config :sos_bharat, SosBharatWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [formats: [json: SosBharatWeb.ErrorJSON], layout: false],
  pubsub_server: SosBharat.PubSub

# Integrations: each one is a behaviour with a config-selected implementation.
config :sos_bharat,
  sms_provider: SosBharat.Sms.Log,
  push_provider: SosBharat.Notifications.Push.Log,
  storage: SosBharat.Media.Storage.Local,
  room_service: SosBharat.Media.LiveKit.Twirp,
  news_sources: [SosBharat.News.Sources.Rss, SosBharat.News.Sources.Mediastack],
  cache_enabled: true,
  # Feed shuffle strength (±share of a post's score), overridable in admin as `feed.shuffle`.
  feed_shuffle: 0.12

config :sos_bharat, Oban,
  engine: Oban.Engines.Basic,
  notifier: Oban.Notifiers.Postgres,
  repo: SosBharat.Repo,
  queues: [sos: 20, push: 20, default: 10, news: 2, maintenance: 2],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 7 * 24 * 3600},
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
    {Oban.Plugins.Cron,
     timezone: "Etc/UTC",
     crontab: [
       {"*/10 * * * *", SosBharat.Safety.Workers.SosAutoResolve},
       {"*/5 * * * *", SosBharat.Care.Workers.CheckinTick},
       {"* * * * *", SosBharat.Care.Workers.TripTick},
       {"40 21 * * *", SosBharat.Care.Workers.TripPurge},
       {"15 * * * *", SosBharat.News.Workers.FetchNews, args: %{"kind" => "rss"}},
       {"30 */6 * * *", SosBharat.News.Workers.FetchNews, args: %{"kind" => "mediastack"}},
       {"0 22 * * *", SosBharat.Accounts.Workers.PurgeDeletedUsers},
       {"0 21 * * *", SosBharat.Accounts.Workers.CleanupOtps},
       {"30 0,6,12,18 * * *", SosBharat.Community.Workers.ActivityDigest},
       {"30 20 * * *", SosBharat.Moderation.Workers.Promote}
     ]}
  ]

# Never log these request/response parameters (Phoenix replaces them with [FILTERED]).
config :phoenix, :filter_parameters, [
  "phone",
  "code",
  "otp",
  "token",
  "access_token",
  "refresh_token",
  "password",
  "push_token",
  "totp_code",
  "secret"
]

config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id, :user_id]

config :phoenix, :json_library, Jason

config :mime, :types, %{"application/problem+json" => ["problem+json"]}

import_config "#{config_env()}.exs"
