import Config

# Runtime configuration from environment variables (all environments). Every variable is
# documented in .env.example. Dev and test work with no variables set.

env = fn name, default ->
  System.get_env(name) |> then(&if(&1 in [nil, ""], do: default, else: &1))
end

int = fn name, default ->
  name |> env.(nil) |> then(&if(&1, do: String.to_integer(&1), else: default))
end

bool = fn name, default ->
  name |> env.(nil) |> then(&if(&1, do: &1 in ~w(true 1 yes), else: default))
end

list = fn name, default ->
  name
  |> env.(nil)
  |> then(
    &if(&1,
      do: &1 |> String.split(",", trim: true) |> Enum.map(fn s -> String.trim(s) end),
      else: default
    )
  )
end

if System.get_env("PHX_SERVER") do
  config :sos_bharat, SosBharatWeb.Endpoint, server: true
end

# "production" (default for prod builds), "e2e" (the e2e stack: a prod build with test
# conveniences), "development" or "test".
app_env = env.("APP_ENV", %{prod: "production", dev: "development", test: "test"}[config_env()])
production? = app_env == "production"

port = int.("PORT", if(config_env() == :test, do: 4102, else: 4100))
public_url = env.("PUBLIC_URL", "http://localhost:#{port}")

config :sos_bharat, SosBharatWeb.Endpoint, http: [port: port]

# Separate keys: user access JWTs, admin JWTs, refresh-token HMAC pepper, OTP HMAC pepper.
# Dev/test get fixed values; prod refuses to boot unless each is set and >= 32 bytes.
dev_key = fn purpose -> "dev-only-#{purpose}-key-not-for-production-0123456789" end

config :sos_bharat, :auth,
  jwt_secret: env.("JWT_SECRET", dev_key.("jwt")),
  admin_jwt_secret: env.("ADMIN_JWT_SECRET", dev_key.("admin-jwt")),
  refresh_pepper: env.("REFRESH_TOKEN_PEPPER", dev_key.("refresh")),
  otp_pepper: env.("OTP_PEPPER", dev_key.("otp")),
  upload_secret: env.("UPLOAD_SIGNING_KEY", dev_key.("upload")),
  totp_key: env.("TOTP_ENCRYPTION_KEY", dev_key.("totp")),
  # Encrypts secrets stored in system_config (storage credentials), SosBharat.SecretBox.
  settings_key: env.("SETTINGS_ENCRYPTION_KEY", dev_key.("settings")),
  access_ttl_s: int.("ACCESS_TOKEN_TTL_S", 15 * 60),
  refresh_ttl_s: int.("REFRESH_TOKEN_TTL_S", 30 * 24 * 3600),
  admin_access_ttl_s: int.("ADMIN_ACCESS_TOKEN_TTL_S", 15 * 60)

config :sos_bharat, :public,
  url: public_url,
  # "production", "staging", "development" or "test": shown in /config so apps and admin can
  # label non-production servers.
  environment: app_env,
  # Optional: the WebSocket URL when it isn't PUBLIC_URL's host (e.g. a separate realtime host).
  socket_url: env.("SOCKET_URL", nil),
  share_base_url: env.("SHARE_BASE_URL", "https://sosbharat.com"),
  # Local storage serves its own files, even when .env also holds the S3 settings.
  media_cdn_url:
    if(System.get_env("STORAGE") == "local",
      do: "#{public_url}/media",
      else: env.("S3_IMAGE_CDN", "#{public_url}/media")
    ),
  map_tile_url: env.("MAP_TILE_URL", "https://tile.openstreetmap.org/{z}/{x}/{y}.png"),
  map_attribution: env.("MAP_ATTRIBUTION", "© OpenStreetMap contributors"),
  # Alerts in the browser: public settings the web app needs to get its Firebase token.
  web_push_vapid_key: env.("FIREBASE_WEB_VAPID_KEY", nil),
  web_push_firebase:
    if(env.("FIREBASE_WEB_API_KEY", nil),
      do: %{
        "apiKey" => env.("FIREBASE_WEB_API_KEY", nil),
        "appId" => env.("FIREBASE_WEB_APP_ID", nil),
        "messagingSenderId" => env.("FIREBASE_WEB_SENDER_ID", nil),
        "projectId" => env.("FIREBASE_PROJECT_ID", nil)
      }
    ),
  tester_device_ids: list.("TESTER_DEVICE_IDS", [])

config :sos_bharat, :sos,
  cancel_seconds: int.("SOS_CANCEL_SECONDS", 10),
  volunteer_delay_seconds: int.("SOS_VOLUNTEER_DELAY_SECONDS", 180),
  nearby_radius_m: int.("SOS_NEARBY_RADIUS_M", 1000)

config :sos_bharat, :http,
  trust_proxy: bool.("TRUST_PROXY", false),
  cors_origins: list.("CORS_ORIGINS", []),
  admin_origins: list.("ADMIN_ORIGINS", ["http://localhost:9100"])

# RATE_LIMITS=off disables request rate limits and daily posting quotas for dev and e2e test
# stacks. Refused in production (below); always on under MIX_ENV=test so the limits stay tested.
rate_limits_enabled = config_env() == :test or env.("RATE_LIMITS", "on") != "off"
config :sos_bharat, :rate_limits_enabled, rate_limits_enabled

config :sos_bharat, :rate_limits,
  otp_per_phone: {int.("RATE_OTP_PER_PHONE", 3), :timer.minutes(15)},
  otp_per_ip: {int.("RATE_OTP_PER_IP", 10), :timer.hours(1)},
  verify_per_phone: {int.("RATE_VERIFY_PER_PHONE", 10), :timer.minutes(15)},
  writes_per_user: {int.("RATE_WRITES_PER_USER", 120), :timer.minutes(1)},
  sos_create: {int.("RATE_SOS_PER_HOUR", 5), :timer.hours(1)},
  posts: {int.("RATE_POSTS_PER_HOUR", 20), :timer.hours(1)},
  comments: {int.("RATE_COMMENTS_PER_MIN", 10), :timer.minutes(1)},
  likes: {int.("RATE_LIKES_PER_MIN", 60), :timer.minutes(1)},
  uploads: {int.("RATE_UPLOADS_PER_HOUR", 60), :timer.hours(1)},
  calls: {int.("RATE_CALLS_PER_HOUR", 30), :timer.hours(1)},
  contacts: {int.("RATE_CONTACTS_PER_HOUR", 30), :timer.hours(1)},
  sos_id_lookup: {int.("RATE_SOS_ID_LOOKUPS_PER_DAY", 20), :timer.hours(24)},
  orders: {int.("RATE_ORDERS_PER_HOUR", 10), :timer.hours(1)},
  checkin_suggestions: {int.("RATE_CHECKIN_SUGGESTIONS_PER_WEEK", 1), :timer.hours(24 * 7)},
  trips: {int.("RATE_TRIPS_PER_DAY", 20), :timer.hours(24)},
  admin_login: {int.("RATE_ADMIN_LOGIN", 5), :timer.minutes(15)}

config :sos_bharat, SosBharat.Sms.StewIndia,
  base_url: env.("SMS_BASE_URL", "http://sms.stewindia.com/sms-panel/api/http/index.php"),
  user: env.("SMS_USER", nil),
  api_key: env.("SMS_API_KEY", nil),
  sender_id: env.("SMS_SENDER_ID", nil),
  template_id: env.("SMS_TEMPLATE_ID", "1407173149479902847")

config :sos_bharat, SosBharat.Notifications.Push.Fcm,
  project_id: env.("FIREBASE_PROJECT_ID", nil),
  client_email: env.("FIREBASE_CLIENT_EMAIL", nil),
  private_key: env.("FIREBASE_PRIVATE_KEY", "") |> String.replace("\\n", "\n"),
  muted: bool.("MUTE_PUSH_NOTIFICATIONS", false)

s3_region = env.("S3_REGION", "ap-south-1")

config :sos_bharat, SosBharat.Media.Storage.S3,
  endpoint: env.("S3_ENDPOINT", "https://s3.#{s3_region}.amazonaws.com"),
  region: s3_region,
  bucket: env.("S3_BUCKET", nil),
  access_key: env.("S3_ACCESS_KEY", nil),
  secret_key: env.("S3_SECRET_KEY", nil),
  prefix: env.("S3_PUBLIC_FOLDER", "")

config :sos_bharat, SosBharat.Media.Storage.Local,
  dir: env.("LOCAL_UPLOAD_DIR", Path.expand("../priv/uploads", __DIR__)),
  base_url: public_url

config :sos_bharat, :livekit,
  url: env.("LIVEKIT_URL", "ws://localhost:7880"),
  api_url: env.("LIVEKIT_API_URL", "http://localhost:7880"),
  api_key: env.("LIVEKIT_API_KEY", "devkey"),
  api_secret: env.("LIVEKIT_API_SECRET", "devsecret_devsecret_devsecret_devsecret"),
  token_ttl_s: int.("LIVEKIT_TOKEN_TTL_S", 2 * 3600),
  egress_enabled: bool.("LIVEKIT_EGRESS_ENABLED", false)

config :sos_bharat, :calls,
  turn_secret: env.("TURN_SECRET", "dev-turn-secret"),
  ice_urls:
    list.("ICE_URLS", ["turn:localhost:3478?transport=udp", "turn:localhost:3478?transport=tcp"]),
  stun_urls: list.("STUN_URLS", ["stun:stun.l.google.com:19302"]),
  ttl_s: int.("ICE_TTL_S", 6 * 3600)

config :sos_bharat, :admin_app_url, env.("ADMIN_APP_URL", "http://localhost:9100")

config :sos_bharat, :news, mediastack_api_key: env.("MEDIASTACK_API_KEY", nil)

if config_env() != :test do
  config :sos_bharat,
    sms_provider:
      (case env.("SMS_PROVIDER", if(config_env() == :prod, do: "stew_india", else: "log")) do
         "stew_india" -> SosBharat.Sms.StewIndia
         _ -> SosBharat.Sms.Log
       end),
    push_provider:
      (case env.("PUSH_PROVIDER", if(config_env() == :prod, do: "fcm", else: "log")) do
         "fcm" -> SosBharat.Notifications.Push.Fcm
         _ -> SosBharat.Notifications.Push.Log
       end),
    # Storage is chosen at runtime from the active storage profile (admin → System → Storage,
    # SosBharat.Media.StorageSettings); STORAGE and S3_* only seed the "default" profile.
    storage: nil
end

# The e2e stack loads the demo data with its fixtures (SosBharat.E2E).
if app_env == "e2e", do: config(:sos_bharat, :demo_seeds, true)

config :sos_bharat, :storage_default,
  provider: env.("STORAGE", if(System.get_env("S3_BUCKET"), do: "s3", else: "local"))

if config_env() == :prod do
  if production? and not rate_limits_enabled,
    do: raise("RATE_LIMITS=off is not allowed in production (APP_ENV=production)")

  database_url =
    System.get_env("DATABASE_URL") ||
      raise "environment variable DATABASE_URL is missing (ecto://USER:PASS@HOST/DATABASE)"

  for name <- ~w(JWT_SECRET ADMIN_JWT_SECRET REFRESH_TOKEN_PEPPER OTP_PEPPER UPLOAD_SIGNING_KEY
                 TOTP_ENCRYPTION_KEY SETTINGS_ENCRYPTION_KEY LIVEKIT_API_SECRET TURN_SECRET) do
    value = System.get_env(name) || raise "environment variable #{name} is missing"

    # The e2e stack (APP_ENV=e2e) reuses the dev LiveKit/coturn secrets.
    if production? and (byte_size(value) < 32 or String.starts_with?(value, "dev-")) do
      raise "environment variable #{name} is too weak: use at least 32 random bytes (openssl rand -base64 48)"
    end
  end

  if System.get_env("JWT_SECRET") == System.get_env("ADMIN_JWT_SECRET") do
    raise "JWT_SECRET and ADMIN_JWT_SECRET must be different"
  end

  System.get_env("LIVEKIT_API_KEY") || raise "environment variable LIVEKIT_API_KEY is missing"

  # The configured integrations must have their credentials.
  required = fn names ->
    for n <- names, do: System.get_env(n) || raise("environment variable #{n} is missing")
  end

  if env.("SMS_PROVIDER", "stew_india") == "stew_india",
    do: required.(~w(SMS_USER SMS_API_KEY SMS_SENDER_ID))

  if env.("PUSH_PROVIDER", "fcm") == "fcm",
    do: required.(~w(FIREBASE_PROJECT_ID FIREBASE_CLIENT_EMAIL FIREBASE_PRIVATE_KEY))

  # Only the first-boot default: once a storage profile is saved in admin, these are not read.
  if System.get_env("STORAGE") == "s3",
    do: required.(~w(S3_BUCKET S3_ACCESS_KEY S3_SECRET_KEY S3_IMAGE_CDN))

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :sos_bharat, SosBharat.Repo,
    url: database_url,
    pool_size: int.("POOL_SIZE", 10),
    socket_options: maybe_ipv6

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise "environment variable SECRET_KEY_BASE is missing (mix phx.gen.secret)"

  host = System.get_env("PHX_HOST") || "api.sosbharat.com"

  config :sos_bharat, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :sos_bharat, SosBharatWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    # Behind nginx: listen on loopback (BIND_IP=0.0.0.0 inside Docker, with the port published
    # to the host's loopback only). Idle connections are closed after 60 s.
    http: [
      ip:
        case :inet.parse_address(String.to_charlist(env.("BIND_IP", "127.0.0.1"))) do
          {:ok, ip} -> ip
          _ -> raise "BIND_IP is not a valid IP address"
        end,
      thousand_island_options: [read_timeout: 60_000]
    ],
    check_origin: ["https://#{host}"] ++ list.("CORS_ORIGINS", []) ++ list.("ADMIN_ORIGINS", []),
    secret_key_base: secret_key_base
end
