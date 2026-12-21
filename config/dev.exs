import Config

config :sos_bharat, SosBharat.Repo,
  username: "sosbharat",
  password: "sosbharat",
  hostname: "localhost",
  port: 55_440,
  database: "sosbharat_dev",
  stacktrace: true,
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

config :sos_bharat, SosBharatWeb.Endpoint,
  http: [ip: {0, 0, 0, 0}],
  check_origin: false,
  code_reloader: true,
  debug_errors: false,
  secret_key_base: "y7aem5JnKkgtAtQHSY0xLLl0+vvTtzoAjOSK6Wem4VzZ/Y4e9gzpMHoTLYEjdik7",
  watchers: []

config :sos_bharat, dev_routes: true

# Dev only: the seeded test users sign in with a fixed OTP and no SMS is sent.
config :sos_bharat,
  fixed_otps: Map.new(1..5, fn n -> {"+91999990000#{n}", "123456"} end)

config :logger, :default_formatter,
  format: "[$level] $metadata$message\n",
  metadata: [:request_id]

config :phoenix, :stacktrace_depth, 20
config :phoenix, :plug_init_mode, :runtime

# Dev only: the Log SMS provider prints OTP codes.
config :sos_bharat, :log_otps, true

# Dev only: seeds add demo users, posts, news and the dev admin.
config :sos_bharat, :demo_seeds, true
