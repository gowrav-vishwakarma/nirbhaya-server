# Seeds: point rules, config defaults, admin roles, and (dev only) demo data.
#
#     bin/mix run priv/repo/seeds.exs
#
# Safe to re-run: everything is upserted.
import Ecto.Query
alias SosBharat.{Repo, Settings}
alias SosBharat.Accounts.User
alias SosBharat.Admin.{AdminUser, Role, RolePermission}
alias SosBharat.Community.Post
alias SosBharat.News.Article
alias SosBharat.Rewards.PointRule
alias SosBharat.Safety.{EmergencyContact, Place}

now = DateTime.utc_now()

# ---------------------------------------------------------------- point rules
rules = [
  {"register_user", 10, "once"},
  {"app_open", 1, "daily"},
  {"register_volunteer", 50, "always"},
  {"referral_giver", 10, "always"},
  {"referral_acceptor", 10, "once"},
  {"sos_accepted", 20, "always"},
  {"sos_helped", 30, "always"},
  {"post_created", 2, "daily"},
  {"become_ambassador", 100, "once"}
]

for {action, points, freq} <- rules do
  Repo.insert!(
    %PointRule{action: action, points: points, frequency: freq, active: true, conditions: %{}},
    on_conflict: {:replace, [:points, :frequency, :updated_at]},
    conflict_target: :action
  )
end

# ---------------------------------------------------------------- config defaults (only if missing)
defaults = %{
  "sos.cancel_seconds" => 10,
  "sos.volunteer_delay_seconds" => 180,
  "sos.nearby_radius_m" => 1000,
  "sos.wider_radius_factor" => 3,
  "sos.auto_resolve_hours" => 24,
  "retention.sos_location_days" => 90,
  "app.version.latest" => "3.0.0",
  "app.version.minimum" => "3.0.0",
  "app.version.force_update" => false,
  "review_accounts" => [],
  "features.community" => true,
  "features.news" => true,
  "features.post_kinds" => ["job", "help", "classified", "offer", "request"]
}

for {key, value} <- defaults do
  unless Repo.get(SosBharat.SystemConfig, key), do: Settings.put(key, value)
end

# ---------------------------------------------------------------- search synonyms (§7.2)
Repo.insert_all(
  "search_synonyms",
  for(
    {term, canonical} <- SosBharat.Search.Synonyms.defaults(),
    do: %{term: term, canonical: canonical, inserted_at: now, updated_at: now}
  ),
  on_conflict: :nothing
)

# ---------------------------------------------------------------- admin roles
permissions = SosBharat.Admin.permissions()

roles = %{
  "super_admin" => [],
  "moderator" =>
    ~w(stats.read posts.read posts.moderate users.read feedback.read news.read news.write
       shops.read shops.moderate care.read),
  "sos_operator" =>
    ~w(stats.read sos.read sos.manage sos.watch users.read audit.read care.read care.investigate),
  # For district/state-scoped admins (docs/moderation.md, api.md §2.12a).
  "area_admin" =>
    ~w(stats.read sos.read sos.watch users.read users.block posts.read posts.moderate shops.read
       shops.moderate feedback.read notify.send),
  "area_responder" =>
    ~w(stats.read sos.read sos.watch sos.manage users.read posts.read feedback.read),
  "observer" => ~w(stats.read)
}

for {name, perms} <- roles do
  role = Repo.get_by(Role, name: name) || Repo.insert!(%Role{name: name})
  Repo.delete_all(from p in RolePermission, where: p.role_id == ^role.id)

  Repo.insert_all(
    RolePermission,
    Enum.map(
      perms -- (perms -- permissions),
      &%{role_id: role.id, permission: &1, inserted_at: now}
    )
  )
end

if Application.get_env(:sos_bharat, :demo_seeds, false) do
  # -------------------------------------------------------------- dev admin
  super_role = Repo.get_by!(Role, name: "super_admin")

  # DEV_ADMIN_PASSWORD sets (or resets) the password; otherwise a random one is printed once.
  existing = Repo.get_by(AdminUser, email: "admin@sosbharat.local")
  wanted = System.get_env("DEV_ADMIN_PASSWORD")

  cond do
    existing && wanted ->
      existing |> AdminUser.password_changeset(%{"password" => wanted}) |> Repo.update!()
      IO.puts("\n  Dev admin password reset: admin@sosbharat.local\n")

    existing ->
      :ok

    true ->
      password = wanted || Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)

      %AdminUser{role_id: super_role.id}
      |> AdminUser.changeset(%{email: "admin@sosbharat.local", name: "Dev Admin"})
      |> AdminUser.password_changeset(%{"password" => password})
      |> Repo.insert!()

      IO.puts("\n  Dev admin: admin@sosbharat.local / #{password}\n")
  end

  # -------------------------------------------------------------- demo users near Jaipur
  {lat0, lng0} = {26.9124, 75.7873}
  point = fn dlat, dlng -> SosBharat.Geo.point(lat0 + dlat, lng0 + dlng) end

  # Fixed SOS IDs make manual testing easy (shown as SB-ASHA-22 etc.).
  people = [
    {"+919999900001", "Asha Sharma", "woman_18_35", "techITProfessional", "ASHA22"},
    {"+919999900002", "Ravi Meena", "man_18_35", "healthcareMedicalWorker", "RAVI22"},
    {"+919999900003", "Meera Joshi", "woman_35_plus", "socialWorker", "MEERA2"},
    {"+919999900004", "Arjun Singh", "man_35_plus", "shopOwner", "ARJUN2"},
    {"+919999900005", "Kavita Rao", "senior_woman_60_plus", "retired", "KAVITA"}
  ]

  users =
    for {phone, name, age, prof, sos_id} <- people do
      user =
        Repo.get_by(User, phone: phone) ||
          Repo.insert!(%User{phone: phone, verified_at: now})

      user
      |> Ecto.Changeset.change(
        name: name,
        age_group: age,
        profession: prof,
        city: "Jaipur",
        state: "Rajasthan",
        pincode: "302001",
        sos_id: sos_id
      )
      |> Repo.update!()
    end

  [u1, u2, u3, u4, u5] = users

  # Contacts: Asha has Ravi (accepted) and Meera (pending); Ravi has Asha; Arjun has Kavita
  # and someone not on the app yet.
  contact = fn owner, name, phone, contact_user, status, primary ->
    Repo.insert!(
      %EmergencyContact{
        user_id: owner.id,
        name: name,
        phone: phone,
        contact_user_id: contact_user && contact_user.id,
        status: status,
        is_primary: primary
      },
      on_conflict: :nothing,
      conflict_target: [:user_id, :phone]
    )
  end

  contact.(u1, "Ravi", u2.phone, u2, "accepted", true)
  contact.(u1, "Meera", u3.phone, u3, "pending", false)
  contact.(u2, "Asha", u1.phone, u1, "accepted", true)
  contact.(u4, "Kavita", u5.phone, u5, "accepted", true)
  contact.(u4, "Brother", "+919812345678", nil, "pending", false)

  # Volunteer places within ~1 km of the city centre (and ≥ 500 m apart per user).
  places = [
    {u1, "Home", 0.0, 0.0},
    {u2, "Home", 0.004, 0.003},
    {u2, "Clinic", 0.012, -0.004},
    {u3, "Home", -0.005, 0.002},
    {u4, "Shop", 0.002, -0.006},
    {u5, "Home", 0.03, 0.03}
  ]

  for {u, name, dlat, dlng} <- places do
    unless Repo.exists?(from p in Place, where: p.user_id == ^u.id and p.name == ^name) do
      Repo.insert!(%Place{user_id: u.id, name: name, kind: "volunteer", geo: point.(dlat, dlng)})
    end
  end

  # -------------------------------------------------------------- local commerce
  # Three shops with different delivery rules, sections, priced items and some orders.
  alias SosBharat.Commerce
  alias SosBharat.Commerce.{CatalogItem, CatalogSection, Order, Shop, ShopReview}

  all_day = Map.new(Commerce.Hours.days(), &{&1, [["00:00", "24:00"]]})
  daytime = Map.new(Commerce.Hours.days(), &{&1, [["07:00", "23:00"]]})

  shop_specs = [
    {u4,
     %{
       name: "Arjun Kirana Store",
       slug: "arjun-kirana-store",
       category: "grocery",
       description: "Daily groceries, dairy and snacks. Home delivery in 3 km.",
       place_name: "Near MI Road",
       address_text: "Shop 4, MI Road, Jaipur",
       geo: point.(0.002, -0.006),
       opening_hours: daytime,
       does_delivery: true,
       delivery_range_m: 3000,
       delivery_charge: %{"type" => "flat", "flat_paise" => 2000, "free_above_paise" => 30_000},
       min_order_paise: 10_000,
       delivery_eta_text: "30-45 min",
       upi_id: "arjunkirana@upi",
       whatsapp: u4.phone
     },
     [
       {"Dairy",
        [
          {"Amul Taaza milk", 2_700, 2_800, "500 ml", true},
          {"Paneer", 9_000, nil, "200 g", true},
          {"Curd", 3_500, nil, "400 g", false}
        ]},
       {"Staples",
        [
          {"Aashirvaad atta", 24_500, 27_000, "5 kg", true},
          {"Toor dal", 16_000, nil, "1 kg", true},
          {"Basmati rice (loose)", nil, nil, "per kg", true}
        ]},
       {"Snacks",
        [{"Samosa", 1_500, nil, "piece", true}, {"Bikaneri bhujia", 6_000, 6_500, "400 g", true}]}
     ]},
    {u3,
     %{
       name: "Meera's Home Kitchen",
       slug: "meeras-home-kitchen",
       category: "home_food",
       description: "Fresh Rajasthani thali and tiffin, cooked at home.",
       place_name: "Bani Park",
       geo: point.(-0.005, 0.002),
       opening_hours: daytime,
       does_delivery: true,
       delivery_range_m: 5000,
       delivery_charge: %{"type" => "per_km", "base_paise" => 1000, "per_km_paise" => 800},
       min_order_paise: 15_000,
       delivery_eta_text: "45-60 min",
       delivery_note: "Lunch orders before 12:30 please.",
       upi_id: nil,
       whatsapp: u3.phone
     },
     [
       {"Thali",
        [
          {"Rajasthani thali", 18_000, nil, "plate", true},
          {"Mini thali", 12_000, nil, "plate", true}
        ]},
       {"Specials",
        [
          {"Dal baati churma", 22_000, nil, "plate", true},
          {"Party order (10+ plates)", nil, nil, nil, true}
        ]}
     ]},
    {u2,
     %{
       name: "Ravi Medicos",
       slug: "ravi-medicos",
       category: "medical_stores",
       description: "24x7 pharmacy. Prescription medicines need a photo on WhatsApp.",
       place_name: "Near the clinic",
       geo: point.(0.012, -0.004),
       opening_hours: all_day,
       does_delivery: true,
       delivery_range_m: 6000,
       delivery_charge: %{
         "type" => "distance_slabs",
         "slabs" => [
           %{"upto_m" => 2000, "paise" => 0},
           %{"upto_m" => 4000, "paise" => 3000},
           %{"upto_m" => 6000, "paise" => 5000}
         ]
       },
       min_order_paise: 0,
       delivery_eta_text: "20 min",
       upi_id: "ravimedicos@upi",
       whatsapp: u2.phone
     },
     [
       {"OTC",
        [
          {"Paracetamol 500 mg", 3_000, 3_200, "strip of 15", true},
          {"ORS sachet", 2_100, nil, "sachet", true}
        ]},
       {"First aid",
        [
          {"Bandage roll", 4_500, nil, "roll", true},
          {"Digital thermometer", 19_900, 25_000, "piece", false}
        ]}
     ]}
  ]

  shops =
    for {owner, attrs, sections} <- shop_specs do
      shop = Repo.get_by(Shop, user_id: owner.id) || %Shop{user_id: owner.id}
      # Demo shops take online orders; their owners "acknowledged" WhatsApp orders (§5.1).
      attrs =
        Map.merge(
          %{
            accepting_orders: true,
            whatsapp_orders_ack_at: shop.whatsapp_orders_ack_at || DateTime.utc_now()
          },
          Map.new(attrs)
        )

      shop = shop |> Ecto.Changeset.change(attrs) |> Repo.insert_or_update!()

      for {{section_name, items}, spos} <- Enum.with_index(sections),
          section =
            Repo.get_by(CatalogSection, shop_id: shop.id, name: section_name) ||
              Repo.insert!(%CatalogSection{shop_id: shop.id, name: section_name, position: spos}),
          {{title, price, mrp, unit, in_stock}, ipos} <- Enum.with_index(items) do
        unless Repo.get_by(CatalogItem, shop_id: shop.id, title: title) do
          Repo.insert!(%CatalogItem{
            shop_id: shop.id,
            section_id: section.id,
            title: title,
            price_paise: price,
            mrp_paise: mrp,
            unit_label: unit,
            in_stock: in_stock,
            position: spos * 100 + ipos
          })
        end
      end

      shop
    end

  [kirana, kitchen, _medicos] = shops

  item = fn shop, title -> Repo.get_by!(CatalogItem, shop_id: shop.id, title: title) end

  seed_order = fn key, buyer, shop, lines, fulfilment, history ->
    unless Repo.get_by(Order, buyer_id: buyer.id, idempotency_key: key) do
      snapshot =
        for {title, qty} <- lines do
          i = item.(shop, title)

          %{
            "catalog_item_id" => i.id,
            "title" => i.title,
            "unit_label" => i.unit_label,
            "qty" => qty,
            "unit_price_paise" => i.price_paise,
            "note" => nil
          }
        end

      subtotal = Enum.reduce(snapshot, 0, &(&1["unit_price_paise"] * &1["qty"] + &2))
      buyer_geo = point.(0.0, 0.0)

      {distance, charge} =
        if fulfilment == "delivery" do
          %{rows: [[d]]} =
            Repo.query!("SELECT ST_Distance($1::geography, $2::geography)", [shop.geo, buyer_geo])

          {:ok, c} = Commerce.Quote.charge(shop.delivery_charge, round(d), subtotal)
          {round(d), c}
        else
          {nil, 0}
        end

      %{rows: [[id]]} = Repo.query!("SELECT nextval(pg_get_serial_sequence('orders', 'id'))")
      status = history |> List.last()

      Repo.insert!(%Order{
        id: id,
        number: Commerce.order_number(id, now),
        buyer_id: buyer.id,
        shop_id: shop.id,
        seller_id: shop.user_id,
        shop_name: shop.name,
        items: snapshot,
        fulfilment: fulfilment,
        delivery_address_text:
          if(fulfilment == "delivery", do: "#{buyer.name}, near MI Road, Jaipur"),
        delivery_geo: if(fulfilment == "delivery", do: buyer_geo),
        distance_m: distance,
        subtotal_paise: subtotal,
        delivery_charge_paise: charge,
        total_paise: subtotal + charge,
        payment_method: "cash",
        status: status,
        status_history:
          Enum.map(history, fn s ->
            %{
              "status" => s,
              "at" => DateTime.to_iso8601(now),
              "by" => if(s == "placed", do: "buyer", else: "shop")
            }
          end),
        idempotency_key: key
      })
    end
  end

  seed_order.(
    "seed-order-1",
    u1,
    kirana,
    [{"Amul Taaza milk", 4}, {"Aashirvaad atta", 1}],
    "delivery",
    ~w(placed accepted preparing out_for_delivery delivered)
  )

  seed_order.(
    "seed-order-2",
    u5,
    kirana,
    [{"Samosa", 6}, {"Paneer", 1}],
    "delivery",
    ~w(placed accepted)
  )

  seed_order.("seed-order-3", u1, kitchen, [{"Rajasthani thali", 2}], "delivery", ~w(placed))

  seed_order.(
    "seed-order-4",
    u5,
    kitchen,
    [{"Mini thali", 2}],
    "pickup",
    ~w(placed accepted ready_for_pickup)
  )

  delivered = Repo.get_by(Order, buyer_id: u1.id, idempotency_key: "seed-order-1")

  if delivered && !Repo.get_by(ShopReview, order_id: delivered.id) do
    Repo.insert!(%ShopReview{
      shop_id: kirana.id,
      order_id: delivered.id,
      buyer_id: u1.id,
      rating: 5,
      text: "Quick delivery, fresh milk."
    })
  end

  Repo.query!("""
  UPDATE shops s SET
    orders_count = (SELECT count(*) FROM orders o WHERE o.shop_id = s.id),
    rating_count = r.n, rating_avg = coalesce(r.avg, 0)
  FROM (SELECT s2.id, count(v.id) AS n, round(avg(v.rating)::numeric, 2)::float8 AS avg
        FROM shops s2 LEFT JOIN shop_reviews v ON v.shop_id = s2.id GROUP BY s2.id) r
  WHERE r.id = s.id
  """)

  # Posts.
  posts = [
    {u1, "post", "Street lights out near MI Road",
     "The lights near the bus stop have been off for 3 days. Please take care at night.",
     ["safety", "jaipur"], 0.001, 0.001},
    {u2, "post", "Free BP check camp on Sunday",
     "Our clinic runs a free blood pressure check from 9 to 12.", ["health"], 0.004, 0.003},
    {u3, "testimonial", "Thank you volunteers",
     "Two volunteers reached my mother within 5 minutes last week. Grateful!", ["thanks"], -0.005,
     0.002},
    {u4, "business", "Fresh milk and groceries delivered",
     "Free delivery above ₹300 within 3 km.", ["grocery"], 0.002, -0.006}
  ]

  for {u, kind, title, body, tags, dlat, dlng} <- posts do
    unless Repo.exists?(from p in Post, where: p.user_id == ^u.id and p.title == ^title) do
      Repo.insert!(%Post{
        user_id: u.id,
        kind: kind,
        title: title,
        body: body,
        tags: tags,
        geo: point.(dlat, dlng),
        business_category: if(kind == "business", do: kirana.category),
        whatsapp: if(kind == "business", do: u4.phone),
        shop_id: if(kind == "business", do: kirana.id)
      })
    end
  end

  # News.
  news = [
    {"Women helpline 1091 now answers in Hindi and Gujarati", ["general"], true, true},
    {"How to share your live location with family", ["technology"], true, false},
    {"First-aid basics everyone should know", ["health"], false, false}
  ]

  for {title, cats, indian, emergency} <- news do
    unless Repo.exists?(from a in Article, where: a.title == ^title) do
      Repo.insert!(%Article{
        source: "admin",
        title: title,
        body: "#{title}. This is demo content created by the seed script.",
        categories: cats,
        is_indian: indian,
        is_emergency: emergency,
        published_at: now
      })
    end
  end

  IO.puts("  Demo users +919999900001..05 (OTP 123456 in dev). Jaipur 26.9124,75.7873")
  IO.puts("  Demo shops: arjun-kirana-store, meeras-home-kitchen, ravi-medicos\n")
end
