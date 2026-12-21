import Config

config :sos_bharat, SosBharatWeb.Endpoint,
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    hsts: true,
    exclude: [
      paths: ["/health/live", "/health/ready"],
      hosts: ["localhost", "127.0.0.1", "10.0.2.2"]
    ]
  ]

config :logger, level: :info

config :logger, :default_handler,
  formatter: {LoggerJSON.Formatters.Basic, metadata: [:request_id, :user_id]}

# The e2e image (docker build --build-arg E2E_BUILD=1) compiles in the dev-only routes
# (GET /api/v1/dev/otp/:phone, Swagger UI); normal production images don't contain them.
config :sos_bharat, dev_routes: System.get_env("SOS_E2E_BUILD") == "1"
