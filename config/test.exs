import Config

config :sos_bharat, SosBharat.Repo,
  username: "sosbharat",
  password: "sosbharat",
  hostname: "localhost",
  port: 55_440,
  database: "sos_bharat_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

config :sos_bharat, SosBharatWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4102],
  secret_key_base: "gt/wAIIor73xgt8GjApulM7IULB3olKXmEECHo306IhFFQxEUJMTG5tZxEbiLaEO",
  server: false

config :sos_bharat, Oban, testing: :manual

config :sos_bharat,
  sms_provider: SosBharat.SmsMock,
  push_provider: SosBharat.PushMock,
  storage: SosBharat.StorageMock,
  room_service: SosBharat.RoomServiceMock,
  news_sources: [SosBharat.NewsSourceMock],
  cache_enabled: false,
  # Exact feed order in tests (a test sets `feed.shuffle` to check the shuffle itself).
  feed_shuffle: 0.0,
  fixed_otps: %{}

config :bcrypt_elixir, :log_rounds, 4
config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime

# The missing-media set is loaded per test (the sandbox isn't ready at boot).
config :sos_bharat, :load_missing_media, false

# Dev-only routes (GET /api/v1/dev/otp/:phone) are compiled in so they can be tested.
config :sos_bharat, dev_routes: true
