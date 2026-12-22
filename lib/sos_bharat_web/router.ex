defmodule SosBharatWeb.Router do
  use SosBharatWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
    plug OpenApiSpex.Plug.PutApiSpec, module: SosBharatWeb.ApiSpec
  end

  pipeline :maybe_user do
    plug SosBharatWeb.Plugs.Auth, optional: true
  end

  pipeline :user do
    plug SosBharatWeb.Plugs.Auth
    plug SosBharatWeb.Plugs.WriteRateLimit
  end

  pipeline :admin do
    plug SosBharatWeb.Plugs.AdminAuth
    plug SosBharatWeb.Plugs.AdminGlobalOnly
  end

  scope "/health", SosBharatWeb do
    get "/live", HealthController, :live
    get "/ready", HealthController, :ready
  end

  # Local-disk storage (STORAGE=local only).
  scope "/", SosBharatWeb do
    get "/media/*key", MediaController, :show
    put "/media-upload/*key", MediaController, :upload
  end

  scope "/api/v1" do
    pipe_through :api
    get "/openapi.json", OpenApiSpex.Plug.RenderSpec, []

    if Application.compile_env(:sos_bharat, :dev_routes) do
      get "/docs", OpenApiSpex.Plug.SwaggerUI, path: "/api/v1/openapi.json"
      # Dev and e2e builds only: the last OTP "sent" by the log SMS provider.
      get "/dev/otp/:phone", SosBharatWeb.DevController, :otp
    end
  end

  # Declared before the public `/posts/:id`.
  scope "/api/v1", SosBharatWeb do
    pipe_through [:api, :user]
    get "/posts/feed", PostController, :feed
  end

  # ------------------------------------------------------------------ public
  scope "/api/v1", SosBharatWeb do
    pipe_through [:api, :maybe_user]

    get "/config", MetaController, :config
    get "/business-categories", MetaController, :business_categories
    get "/places/search", MetaController, :places_search
    get "/places/districts", MetaController, :districts
    get "/stats/trust", MetaController, :trust

    post "/auth/otp", AuthController, :otp
    post "/auth/verify", AuthController, :verify
    post "/auth/refresh", AuthController, :refresh

    get "/posts/categories", PostController, :categories
    get "/posts/:id", PostController, :show
    get "/users/:id", UserController, :show
    get "/news", NewsController, :index
    get "/news/categories", NewsController, :categories
    get "/news/:id", NewsController, :show

    get "/shops/nearby", ShopController, :nearby
    get "/shops/:id", ShopController, :show
    post "/shops/:id/quote", ShopController, :quote

    get "/search/nearby", SearchController, :nearby
    get "/search/suggest", SearchController, :suggest
  end

  # ------------------------------------------------------------------ signed-in users
  scope "/api/v1", SosBharatWeb do
    pipe_through [:api, :user]

    post "/auth/logout", AuthController, :logout
    post "/auth/logout-others", AuthController, :logout_others

    # Community moderators (docs/moderation.md §6): the app's Moderate section.
    get "/mod/me", ModController, :me
    get "/mod/reports", ModController, :reports
    post "/mod/reports/:id/resolve", ModController, :resolve_report
    delete "/mod/comments/:id", ModController, :remove_comment
    post "/mod/posts/:id/hold", ModController, :hold_post
    post "/mod/users/:id/mute", ModController, :mute_user
    post "/mod/moderators/:id/flag", ModController, :flag_moderator
    get "/mod/actions", ModController, :actions
    post "/mod/actions/:id/reverse", ModController, :reverse

    get "/me", MeController, :show
    patch "/me", MeController, :update
    patch "/me/settings", MeController, :settings
    put "/me/avatar", MeController, :avatar
    put "/me/devices/current", MeController, :device
    post "/me/deletion", MeController, :request_deletion
    delete "/me/deletion", MeController, :cancel_deletion
    post "/me/activity", MeController, :activity
    get "/me/referrals", MeController, :referrals
    get "/me/usage", MeController, :usage
    get "/me/neighbourhood", MeController, :neighbourhood
    post "/me/sos-id/rotate", MeController, :rotate_sos_id
    get "/users/by-sos-id/:code", UserController, :by_sos_id
    get "/me/points", MeController, :points
    get "/me/certificate", MeController, :certificate

    get "/me/accessories", AccessoryController, :index
    post "/me/accessories", AccessoryController, :create
    patch "/me/accessories/:id", AccessoryController, :update
    delete "/me/accessories/:id", AccessoryController, :delete

    get "/me/trusted-by", ContactController, :trusted_by
    put "/me/last-location", MeController, :last_location
    get "/me/contacts", ContactController, :index
    post "/me/contacts", ContactController, :create
    patch "/me/contacts/:id", ContactController, :update
    delete "/me/contacts/:id", ContactController, :delete
    get "/me/contact-requests", ContactController, :requests
    post "/me/contact-requests/:id/accept", ContactController, :accept
    post "/me/contact-requests/:id/decline", ContactController, :decline

    get "/me/places", PlaceController, :index
    post "/me/places", PlaceController, :create
    patch "/me/places/:id", PlaceController, :update
    delete "/me/places/:id", PlaceController, :delete
    get "/volunteers/nearby", PlaceController, :volunteers_nearby

    post "/sos-events", SosEventController, :create
    get "/sos-events/current", SosEventController, :current
    get "/sos-events/:id", SosEventController, :show
    patch "/sos-events/:id", SosEventController, :update
    post "/sos-events/:id/locations", SosEventController, :locations
    post "/sos-events/:id/escalate", SosEventController, :escalate
    post "/sos-events/:id/cancel", SosEventController, :cancel
    post "/sos-events/:id/resolve", SosEventController, :resolve
    post "/sos-events/:id/owner-ok", SosEventController, :owner_ok
    post "/sos-events/:id/need-help", SosEventController, :need_help
    post "/sos-events/:id/media-token", SosEventController, :media_token
    get "/sos-events/:id/feedback-targets", SosEventController, :feedback_targets
    post "/sos-events/:id/feedback", SosEventController, :feedback
    get "/me/sos-events", SosEventController, :history

    get "/me/sos-alerts", SosAlertController, :index
    get "/me/sos-alerts/unread-count", SosAlertController, :unread_count
    get "/sos-alerts/:id", SosAlertController, :show
    post "/sos-alerts/:id/seen", SosAlertController, :seen
    post "/sos-alerts/:id/accept", SosAlertController, :accept
    post "/sos-alerts/:id/decline", SosAlertController, :decline
    patch "/sos-alerts/:id/responder", SosAlertController, :responder

    get "/calls/ice", CallController, :ice
    post "/calls", CallController, :create
    post "/calls/:id/accept", CallController, :accept
    post "/calls/:id/decline", CallController, :decline
    post "/calls/:id/end", CallController, :finish

    post "/uploads", UploadController, :create
    post "/uploads/:id/complete", UploadController, :complete

    post "/posts", PostController, :create
    patch "/posts/:id", PostController, :update
    delete "/posts/:id", PostController, :delete
    put "/posts/:id/like", PostController, :like
    delete "/posts/:id/like", PostController, :unlike
    put "/posts/:id/rsvp", PostController, :rsvp
    delete "/posts/:id/rsvp", PostController, :unrsvp
    get "/posts/:id/likes", PostController, :likes
    post "/posts/:id/share", PostController, :share
    post "/posts/:id/report", PostController, :report
    # §9.2 the author marks a post done (filled, sold, found).
    post "/posts/:id/close", PostController, :close
    # §9.4 daily check-in
    get "/me/checkin", CheckinController, :show
    put "/me/checkin", CheckinController, :update
    post "/me/checkin/ok", CheckinController, :ok
    get "/me/checkins", CheckinController, :history
    post "/contacts/:user_id/checkin-suggestion", CheckinController, :suggest
    post "/checkin-suggestions/:id/accept", CheckinController, :accept_suggestion
    post "/checkin-suggestions/:id/decline", CheckinController, :decline_suggestion
    # §9.5 safe trip
    post "/trips", TripController, :create
    get "/trips/current", TripController, :current
    get "/trips/shared", TripController, :shared
    get "/trips/:id", TripController, :show
    put "/trips/:id/location", TripController, :location
    post "/trips/:id/ok", TripController, :ok
    post "/trips/:id/arrived", TripController, :arrived
    post "/trips/:id/cancel", TripController, :cancel
    post "/trips/:id/sos", TripController, :sos
    get "/posts/:post_id/comments", CommentController, :index
    post "/posts/:post_id/comments", CommentController, :create
    delete "/comments/:id", CommentController, :delete
    put "/comments/:id/like", CommentController, :like
    delete "/comments/:id/like", CommentController, :unlike
    get "/users/:id/posts", UserController, :posts

    get "/me/shop", MyShopController, :show
    put "/me/shop", MyShopController, :upsert
    delete "/me/shop", MyShopController, :delete
    patch "/me/shop/status", MyShopController, :status
    get "/me/shop/stats", MyShopController, :stats
    get "/me/shop/sections", MyShopController, :sections
    post "/me/shop/sections", MyShopController, :create_section
    put "/me/shop/sections/order", MyShopController, :reorder_sections
    patch "/me/shop/sections/:id", MyShopController, :update_section
    delete "/me/shop/sections/:id", MyShopController, :delete_section
    get "/me/shop/items", MyShopController, :items
    post "/me/shop/items", MyShopController, :create_item
    put "/me/shop/items/order", MyShopController, :reorder_items
    patch "/me/shop/items/:id", MyShopController, :update_item
    delete "/me/shop/items/:id", MyShopController, :delete_item
    patch "/me/shop/items/:id/stock", MyShopController, :stock

    post "/orders", OrderController, :create
    get "/me/orders", OrderController, :index
    get "/orders/:id", OrderController, :show
    post "/orders/:id/status", OrderController, :status
    post "/orders/:id/review", OrderController, :review

    get "/leaderboard", RewardsController, :leaderboard
    get "/suggestions", RewardsController, :suggestions
    post "/suggestions", RewardsController, :create_suggestion
  end

  # ------------------------------------------------------------------ admin
  scope "/api/v1/admin", SosBharatWeb.Admin do
    pipe_through :api

    post "/auth/login", AuthController, :login
    post "/auth/refresh", AuthController, :refresh
    post "/auth/logout", AuthController, :logout
    post "/auth/setup", AuthController, :setup
  end

  scope "/api/v1/admin", SosBharatWeb.Admin do
    pipe_through [:api, :admin]

    get "/me", MeController, :show
    patch "/me", MeController, :update
    post "/me/password", MeController, :password
    post "/me/totp", MeController, :totp

    get "/stats/overview", OpsController, :stats
    get "/stats/heatmap", OpsController, :heatmap

    get "/sos-events", OpsController, :sos_index
    get "/sos-events/:id", OpsController, :sos_show
    get "/sos-events/:id/media-token", OpsController, :sos_media_token
    post "/sos-events/:id/:op", OpsController, :sos_action

    get "/users", OpsController, :users
    get "/users/:id", OpsController, :user
    patch "/users/:id", OpsController, :update_user
    post "/users/:id/block", OpsController, :block_user
    post "/users/:id/unblock", OpsController, :unblock_user
    post "/users/:id/logout-all", OpsController, :logout_user
    delete "/users/:id", OpsController, :delete_user

    get "/posts", OpsController, :posts
    # §9.7 post categories, banned phrases, check-in/trip stats
    get "/post-categories", ModerationController, :categories
    post "/post-categories", ModerationController, :create_category
    patch "/post-categories/:id", ModerationController, :update_category
    delete "/post-categories/:id", ModerationController, :delete_category
    get "/banned-phrases", ModerationController, :phrases
    post "/banned-phrases", ModerationController, :create_phrase
    delete "/banned-phrases/:id", ModerationController, :delete_phrase
    get "/care/stats", CareController, :stats
    post "/care/investigate", CareController, :investigate
    patch "/posts/:id", OpsController, :moderate_post
    get "/reports", OpsController, :reports
    post "/reports/:id/resolve", OpsController, :resolve_report

    # Community moderators (global admins with moderators.manage).
    get "/moderators", ModeratorsController, :index
    post "/moderators", ModeratorsController, :create
    get "/moderators/settings", ModeratorsController, :settings
    post "/moderators/reapply", ModeratorsController, :reapply
    post "/moderators/promotion-block", ModeratorsController, :promotion_block
    get "/moderators/:id", ModeratorsController, :show
    patch "/moderators/:id", ModeratorsController, :update
    get "/moderation-actions", ModeratorsController, :actions
    post "/moderation-actions/:id/reverse", ModeratorsController, :reverse
    get "/moderator-nominations", ModeratorsController, :nominations
    post "/moderator-nominations/:id/approve", ModeratorsController, :approve
    post "/moderator-nominations/:id/decline", ModeratorsController, :decline

    get "/news", ContentController, :news_index
    post "/news", ContentController, :news_create
    post "/news/fetch", ContentController, :news_fetch
    get "/news/sources", ContentController, :news_sources
    put "/news/sources", ContentController, :put_news_sources
    get "/news/:id", ContentController, :news_show
    patch "/news/:id", ContentController, :news_update
    delete "/news/:id", ContentController, :news_delete
    put "/news/:id/translations/:lang", ContentController, :translation_put
    delete "/news/:id/translations/:lang", ContentController, :translation_delete

    get "/point-rules", ContentController, :rules
    post "/point-rules", ContentController, :rule_create
    patch "/point-rules/:id", ContentController, :rule_update
    delete "/point-rules/:id", ContentController, :rule_delete
    get "/leaderboard", ContentController, :leaderboard

    get "/shops", CommerceController, :shops
    get "/shops/:id", CommerceController, :shop
    patch "/shops/:id", CommerceController, :moderate_shop
    get "/orders", CommerceController, :orders
    get "/orders/:id", CommerceController, :order

    get "/suggestions", OpsController, :suggestions
    get "/feedback", OpsController, :feedback

    get "/storage", StorageController, :show
    put "/storage", StorageController, :update
    delete "/storage/profiles/:name", StorageController, :delete
    post "/storage/test", StorageController, :test
    post "/storage/migrate", StorageController, :migrate
    get "/storage/migrate", StorageController, :migration

    get "/search-synonyms", SearchController, :index
    post "/search-synonyms", SearchController, :create
    patch "/search-synonyms/:id", SearchController, :update
    delete "/search-synonyms/:id", SearchController, :delete

    get "/config", OpsController, :config
    put "/config/:key", OpsController, :put_config

    get "/admins", ContentController, :admins
    post "/admins", ContentController, :admin_create
    patch "/admins/:id", ContentController, :admin_update
    delete "/admins/:id", ContentController, :admin_delete
    get "/roles", ContentController, :roles
    post "/roles", ContentController, :role_create
    patch "/roles/:id", ContentController, :role_update
    delete "/roles/:id", ContentController, :role_delete
    get "/permissions", ContentController, :permissions

    get "/audit-log", OpsController, :audit
    post "/notifications/broadcast", OpsController, :broadcast
  end
end
