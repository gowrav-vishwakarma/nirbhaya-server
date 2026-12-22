defmodule SosBharatWeb.Views do
  @moduledoc "JSON shapes of the API (docs/api.md). snake_case, ISO-8601 UTC, `{lat, lng}`."
  alias SosBharat.Accounts.{SosId, User}
  alias SosBharat.Geo
  alias SosBharat.Media.Storage

  def page(rows, next, fun), do: %{data: Enum.map(rows, fun), next_cursor: next}

  # ------------------------------------------------------------------ users

  def user_private(%User{} = u, counts \\ nil) do
    %{
      id: u.id,
      phone: u.phone,
      name: u.name,
      email: u.email,
      avatar_url: Storage.url(u.avatar_key),
      age_group: u.age_group,
      dob: u.dob,
      profession: u.profession,
      city: u.city,
      state: u.state,
      pincode: u.pincode,
      locale: u.locale,
      default_app: u.default_app,
      role: u.role,
      status: u.status,
      is_volunteer: u.is_volunteer,
      auto_notify_nearby: u.auto_notify_nearby,
      sos_share_video: u.sos_share_video,
      sos_record: u.sos_record,
      sos_silent_default: u.sos_silent_default,
      available_for_paid_service: u.available_for_paid_service,
      sos_id: SosId.format(u.sos_id),
      show_full_name: u.show_full_name,
      share_phone_with_contacts: u.share_phone_with_contacts,
      sos_id_rotated_at: u.sos_id_rotated_at,
      referred_by_id: u.referred_by_id,
      is_ambassador: u.is_ambassador,
      ambassador_since: u.ambassador_since,
      socials: u.socials || %{},
      daily_post_limit: u.daily_post_limit,
      daily_like_limit: u.daily_like_limit,
      daily_comment_limit: u.daily_comment_limit,
      points: u.points,
      # A moderator paused their posting until then (api.md §2.12b); reading stays open.
      muted_until: if(SosBharat.Moderation.muted?(u), do: u.muted_until),
      verified_at: u.verified_at,
      deletion_requested_at: u.deletion_requested_at,
      delete_after: u.delete_after,
      inserted_at: u.inserted_at,
      profile_complete: User.profile_complete?(u),
      community_allowed: User.community_allowed?(u),
      # Neighbourhood cell of the first volunteer place (only in /me and auth responses).
      home_cell: if(counts, do: SosBharat.Safety.home_cell(u.id)),
      counts: counts
    }
  end

  @doc "Public profile: the user card plus profession and shop (`%{id, slug, name, category}` or nil)."
  def user_public(%User{} = u, shop \\ nil) do
    u
    |> user_card()
    |> Map.merge(%{profession: u.profession, is_ambassador: u.is_ambassador, shop: shop})
  end

  @doc """
  How one user is shown to another (§6.3): `{id, sos_id, display_name, avatar_url, badges}`.
  Badges: `ambassador`, and `moderator` when `moderation.show_badge` is on (docs/moderation.md).
  Never a phone number. Takes a `%User{}` or a map with the same keys (`:id`/`:user_id`,
  `:name`, `:avatar_key`, `:sos_id`, `:show_full_name`, `:is_ambassador`).
  """
  def user_card(nil), do: nil

  def user_card(u) when is_map(u) do
    # user_id first: a joined row (a responder, a moderator) has its own id as well.
    id = Map.get(u, :user_id) || Map.get(u, :id)

    %{
      id: id,
      sos_id: SosId.format(Map.get(u, :sos_id)),
      display_name: User.display_name(u),
      avatar_url: Storage.url(Map.get(u, :avatar_key)),
      badges:
        Enum.reject(
          [
            Map.get(u, :is_ambassador) && "ambassador",
            SosBharat.Moderation.badge?(id) && "moderator"
          ],
          &(!&1)
        )
    }
  end

  @doc "Admin-only summary (full name)."
  def user_summary(nil), do: nil

  def user_summary(%User{} = u),
    do: %{
      id: u.id,
      name: u.name,
      sos_id: SosId.format(u.sos_id),
      avatar_url: Storage.url(u.avatar_key)
    }

  def device(d) do
    %{
      id: d.id,
      device_uid: d.device_uid,
      platform: d.platform,
      app_version: d.app_version,
      has_push_token: not is_nil(d.push_token),
      last_seen_at: d.last_seen_at
    }
  end

  def accessory(a) do
    %{
      id: a.id,
      kind: a.kind,
      name: a.name,
      identifier: a.identifier,
      profile: a.profile,
      last_seen_at: a.last_seen_at,
      inserted_at: a.inserted_at
    }
  end

  # ------------------------------------------------------------------ safety

  @doc """
  One of my emergency contacts. The phone is shown when I typed it (`added_via: "phone"`) or
  when the contact shares it with contacts (`share_phone_with_contacts`), §6.3.
  """
  def contact(c) do
    cu = if Ecto.assoc_loaded?(c.contact_user), do: c.contact_user, else: nil
    phone? = c.added_via == "phone" or (cu != nil and cu.share_phone_with_contacts)

    %{
      id: c.id,
      name: c.name,
      phone: if(phone?, do: c.phone),
      added_via: c.added_via,
      relationship: c.relationship,
      priority: c.priority,
      is_primary: c.is_primary,
      status: c.status,
      on_app: not is_nil(c.contact_user_id),
      contact_user: cu && Map.put(user_card(cu), :name, cu.name),
      can_raise_sos: c.can_raise_sos,
      share_last_location: c.share_last_location,
      inserted_at: c.inserted_at
    }
  end

  # §8.1 GET /me/trusted-by
  def trusted_by(%{contact: c, user: u} = row) do
    %{
      contact_id: c.id,
      user: user_card(u),
      relationship: c.relationship,
      home_place_name: row.home_place_name,
      has_last_location: row.has_last_location,
      last_location_age_s: row.last_location_age_s,
      open_sos_event_id: row.open_sos_event_id
    }
  end

  def contact_request(c) do
    %{
      id: c.id,
      status: c.status,
      is_primary: c.is_primary,
      # Name and SOS ID only (§6.2).
      from: Map.put(user_card(c.user), :name, c.user.name),
      inserted_at: c.inserted_at
    }
  end

  def place(p),
    do: %{
      id: p.id,
      name: p.name,
      kind: p.kind,
      location: Geo.to_map(p.geo),
      inserted_at: p.inserted_at
    }

  def sos_event(e, extra \\ %{}) do
    %{
      id: e.id,
      user_id: e.user_id,
      status: e.status,
      threat: e.threat,
      location: Geo.to_map(e.geo),
      accuracy_m: e.accuracy_m,
      last_location_at: e.last_location_at,
      contacts_only: e.contacts_only,
      silent: e.silent,
      escalation_level: e.escalation_level,
      alert_at: e.alert_at,
      escalate_at: e.escalate_at,
      informed_count: e.informed_count,
      accepted_count: e.accepted_count,
      trigger_source: e.trigger_source,
      trigger_device_id: e.trigger_device_id,
      media_room: e.media_room,
      note: e.note,
      notes: e.notes || [],
      location_source: e.location_source,
      outcome: e.outcome,
      outcome_text: e.outcome_text,
      raised_by: if(Ecto.assoc_loaded?(e.raised_by) and e.raised_by, do: user_card(e.raised_by)),
      resolved_at: e.resolved_at,
      cancelled_at: e.cancelled_at,
      inserted_at: e.inserted_at
    }
    |> Map.merge(extra)
  end

  @doc """
  SOS details for `viewer` (§6.3):
  * `:owner` / `:admin`: the owner's full name and phone;
  * `:contact`: full name; phone only if the owner shares it with contacts;
  * `:volunteer`: first name, no phone.
  Responders always appear as cards with their first name and never a phone.
  """
  def sos_details(%{event: e, owner: owner, responders: rs} = d, viewer \\ :volunteer) do
    viewer = if viewer == :raiser, do: :contact, else: viewer

    sos_event(e, %{
      owner: owner && sos_owner(owner, viewer),
      raised_by: sos_raiser(d[:raised_by], viewer),
      responders:
        Enum.map(rs, fn r ->
          %{
            id: r.id,
            user_id: r.user_id,
            name: User.first_name(r),
            user: user_card(r),
            status: r.status,
            eta_s: r.eta_s,
            distance_m: r.distance_m && round(r.distance_m),
            location: Geo.to_map(r.geo)
          }
        end)
    })
  end

  # §8.5: the person, contacts and admins see the raiser's card; volunteers and responders only
  # the first name and the relationship label the person gave them.
  defp sos_raiser(nil, _viewer), do: nil

  defp sos_raiser(%{user: u, relationship: rel}, viewer)
       when viewer in [:owner, :admin, :contact],
       do: Map.put(user_card(u), :relationship, rel)

  defp sos_raiser(%{user: u, relationship: rel}, _viewer),
    do: %{first_name: User.first_name(u), relationship: rel}

  defp sos_owner(owner, viewer) do
    card = user_card(owner)

    case viewer do
      v when v in [:owner, :admin] ->
        Map.merge(card, %{name: owner.name, phone: owner.phone})

      :contact ->
        Map.merge(card, %{
          name: owner.name,
          phone: if(owner.share_phone_with_contacts, do: owner.phone)
        })

      _ ->
        Map.merge(card, %{name: User.first_name(owner), phone: nil})
    end
  end

  def alert(a) do
    %{
      id: a.id,
      sos_event_id: a.sos_event_id,
      kind: a.kind,
      status: a.status,
      place_name: a.place_name,
      distance_m: a.distance_m && round(a.distance_m),
      seen_at: a.seen_at,
      responded_at: a.responded_at,
      inserted_at: a.inserted_at,
      sos_event: if(Ecto.assoc_loaded?(a.sos_event), do: alert_event(a.sos_event), else: nil)
    }
  end

  # What a recipient sees of the event in their inbox.
  defp alert_event(e) do
    %{
      id: e.id,
      status: e.status,
      threat: e.threat,
      location: Geo.to_map(e.geo),
      contacts_only: e.contacts_only,
      informed_count: e.informed_count,
      accepted_count: e.accepted_count,
      raised_remotely: not is_nil(e.raised_by_id),
      inserted_at: e.inserted_at
    }
  end

  def responder(r),
    do: %{
      id: r.id,
      sos_event_id: r.sos_event_id,
      user_id: r.user_id,
      status: r.status,
      eta_s: r.eta_s,
      location: Geo.to_map(r.geo),
      accepted_at: r.accepted_at,
      arrived_at: r.arrived_at,
      done_at: r.done_at
    }

  def feedback(f),
    do: %{
      id: f.id,
      sos_event_id: f.sos_event_id,
      giver_id: f.giver_id,
      receiver_id: f.receiver_id,
      rating: f.rating,
      text: f.text,
      inserted_at: f.inserted_at
    }

  # ------------------------------------------------------------------ media

  def upload(u),
    do: %{
      id: u.id,
      key: u.key,
      purpose: u.purpose,
      content_type: u.content_type,
      size: u.size,
      status: u.status,
      url: Storage.url(u.key)
    }

  # ------------------------------------------------------------------ community

  @doc "Post locations are rounded to ~100 m when shown, and hidden when show_location is false."
  def post(post, opts \\ %{}) do
    show? = post.show_location

    %{
      id: post.id,
      kind: post.kind,
      title: post.title,
      body: post.body,
      media_urls: Enum.map(post.media_keys || [], &Storage.url/1),
      video_url: Storage.url(post.video_url),
      location: if(show?, do: rounded(post.geo), else: nil),
      show_location: show?,
      distance_km:
        if(show? and opts[:distance_km], do: Float.round(opts[:distance_km] * 1.0, 1), else: nil),
      tags: post.tags,
      business_category: post.business_category,
      # Kept in step with the shop's visibility rule (Commerce.sync_post_whatsapp, §5.1).
      whatsapp: if(post.kind in ["business", "offer"], do: post.whatsapp, else: nil),
      # §9.2: the author chose "show my number on this post" (Call / WhatsApp buttons).
      show_phone: post.show_phone,
      contact_phone: contact_phone(post),
      shop_id: post.shop_id,
      details: post.details || %{},
      expires_at: post.expires_at,
      priority: post.priority,
      likes_count: post.likes_count,
      comments_count: post.comments_count,
      shares_count: post.shares_count,
      status: post.status,
      liked: opts[:liked] || false,
      going: opts[:going] || false,
      top_comment: if(opts[:top_comment], do: comment(opts[:top_comment])),
      user: if(Ecto.assoc_loaded?(post.user), do: user_card(post.user), else: nil),
      inserted_at: post.inserted_at,
      updated_at: post.updated_at
    }
  end

  defp contact_phone(%{show_phone: true, user: %{phone: phone}}), do: phone
  defp contact_phone(_), do: nil

  defp rounded(nil), do: nil
  defp rounded(geo), do: geo |> Geo.to_map() |> Map.new(fn {k, v} -> {k, Float.round(v, 3)} end)

  def feed_item(%{post: p} = item), do: post(p, item)

  def comment(c) do
    %{
      id: c.id,
      post_id: c.post_id,
      parent_id: c.parent_id,
      body: c.body,
      likes_count: c.likes_count,
      replies_count: c.replies_count,
      user: if(Ecto.assoc_loaded?(c.user), do: user_card(c.user), else: nil),
      inserted_at: c.inserted_at
    }
  end

  # ------------------------------------------------------------------ commerce

  @doc "Shop profile. `owner?` adds the moderation status."
  def shop(%SosBharat.Commerce.Shop{} = s, owner? \\ false) do
    owner = if Ecto.assoc_loaded?(s.user), do: s.user

    %{
      id: s.id,
      slug: s.slug,
      user_id: s.user_id,
      name: s.name,
      category: s.category,
      description: s.description,
      logo_url: Storage.url(s.logo_key),
      cover_url: Storage.url(s.cover_key),
      whatsapp: if(owner?, do: s.whatsapp, else: SosBharat.Commerce.Shop.public_whatsapp(s)),
      phone: if(s.phone_public && owner, do: owner.phone),
      phone_public: s.phone_public,
      location: Geo.to_map(s.geo),
      place_name: s.place_name,
      address_text: s.address_text,
      opening_hours: s.opening_hours,
      is_paused: s.is_paused,
      accepting_orders: s.accepting_orders,
      is_open_now: SosBharat.Commerce.Shop.open_now?(s),
      does_delivery: s.does_delivery,
      delivery_range_m: s.delivery_range_m,
      delivery_charge: s.delivery_charge,
      min_order_paise: s.min_order_paise,
      delivery_eta_text: s.delivery_eta_text,
      delivery_note: s.delivery_note,
      pickup_available: s.pickup_available,
      upi_id: s.upi_id,
      accepts_cash: s.accepts_cash,
      rating_avg: s.rating_avg,
      rating_count: s.rating_count,
      orders_count: s.orders_count
    }
    |> then(
      &if(owner?,
        do:
          Map.merge(&1, %{
            status: s.status,
            whatsapp_orders_ack_at: s.whatsapp_orders_ack_at,
            inserted_at: s.inserted_at
          }),
        else: &1
      )
    )
  end

  def shop_card(%{shop: s} = card) do
    %{
      id: s.id,
      slug: s.slug,
      name: s.name,
      category: s.category,
      logo_url: Storage.url(s.logo_key),
      whatsapp: SosBharat.Commerce.Shop.public_whatsapp(s),
      location: Geo.to_map(s.geo),
      place_name: s.place_name,
      rating_avg: s.rating_avg,
      rating_count: s.rating_count,
      does_delivery: s.does_delivery,
      pickup_available: s.pickup_available,
      min_order_paise: s.min_order_paise,
      delivery_eta_text: s.delivery_eta_text,
      distance_m: card.distance_m,
      delivers_here: card.delivers_here,
      delivery_quote_preview: card.delivery_quote_preview,
      is_open_now: card.is_open_now
    }
  end

  @doc "A /search/nearby result (docs/api.md §7.1)."
  def search_result(%{type: "item", item: i, card: card} = r) do
    %{
      type: "item",
      item: %{
        id: i.id,
        title: i.title,
        unit_label: i.unit_label,
        price_paise: i.price_paise,
        mrp_paise: i.mrp_paise,
        image_url: i.image_keys |> List.first() |> then(&(&1 && Storage.url(&1))),
        in_stock: i.in_stock
      },
      shop: %{
        id: card.shop.id,
        slug: card.shop.slug,
        name: card.shop.name,
        is_open_now: card.is_open_now,
        delivers_here: card.delivers_here
      },
      distance_m: r.distance_m,
      score: r.score
    }
  end

  def search_result(%{type: "shop", card: card} = r),
    do: %{type: "shop", shop: shop_card(card), distance_m: r.distance_m, score: r.score}

  def search_result(%{type: "post", post: p} = r),
    do: %{
      type: "post",
      post: post(p, %{distance_km: r.distance_km}),
      distance_m: r.distance_m,
      score: r.score
    }

  def synonym(s),
    do: %{id: s.id, term: s.term, canonical: s.canonical, updated_at: s.updated_at}

  def section(c), do: %{id: c.id, name: c.name, position: c.position}

  def catalog_item(i) do
    %{
      id: i.id,
      shop_id: i.shop_id,
      section_id: i.section_id,
      title: i.title,
      description: i.description,
      image_urls: Enum.map(i.image_keys || [], &Storage.url/1),
      price_paise: i.price_paise,
      mrp_paise: i.mrp_paise,
      unit_label: i.unit_label,
      in_stock: i.in_stock,
      max_per_order: i.max_per_order,
      position: i.position,
      status: i.status
    }
  end

  @doc """
  An order for `viewer` (`:buyer`, `:shop` or `:admin`). The shop sees the buyer's phone and
  delivery address only once it has accepted the order.
  """
  def order(%SosBharat.Commerce.Order{} = o, viewer) do
    contact? = viewer in [:buyer, :admin] or SosBharat.Commerce.Order.accepted?(o)
    buyer = if Ecto.assoc_loaded?(o.buyer), do: o.buyer
    shop = if Ecto.assoc_loaded?(o.shop), do: o.shop

    %{
      id: o.id,
      number: o.number,
      status: o.status,
      status_history: o.status_history,
      cancel_reason: o.cancel_reason,
      fulfilment: o.fulfilment,
      items: o.items,
      subtotal_paise: o.subtotal_paise,
      delivery_charge_paise: o.delivery_charge_paise,
      total_paise: o.total_paise,
      payment_method: o.payment_method,
      buyer_note: o.buyer_note,
      distance_m: o.distance_m,
      delivery_address_text: if(contact?, do: o.delivery_address_text),
      delivery_location: if(contact?, do: Geo.to_map(o.delivery_geo)),
      buyer:
        buyer &&
          Map.merge(user_card(buyer), %{
            name: if(contact?, do: buyer.name, else: User.display_name(buyer)),
            phone: if(contact?, do: buyer.phone)
          }),
      shop: order_shop(o, shop),
      reviewed: Ecto.assoc_loaded?(o.review) and not is_nil(o.review),
      inserted_at: o.inserted_at,
      updated_at: o.updated_at
    }
  end

  defp order_shop(o, nil), do: %{id: o.shop_id, name: o.shop_name}

  defp order_shop(_o, s) do
    owner = if Ecto.assoc_loaded?(s.user), do: s.user

    %{
      id: s.id,
      slug: s.slug,
      name: s.name,
      logo_url: Storage.url(s.logo_key),
      whatsapp: SosBharat.Commerce.Shop.public_whatsapp(s),
      phone: if(s.phone_public && owner, do: owner.phone),
      location: Geo.to_map(s.geo),
      upi_id: s.upi_id
    }
  end

  def review(r) do
    %{
      rating: r.rating,
      text: r.text,
      name: User.display_name(r.user),
      user: user_card(r.user),
      inserted_at: r.inserted_at
    }
  end

  # ------------------------------------------------------------------ news

  def news(a) do
    t = if Ecto.assoc_loaded?(a.translations), do: List.first(a.translations), else: nil

    %{
      id: a.id,
      source: a.source,
      source_url: a.source_url,
      title: (t && t.title) || a.title,
      body: (t && t.body) || a.body,
      language: (t && t.language) || a.language,
      image_url: Storage.url(a.image_url),
      categories: a.categories,
      is_indian: a.is_indian,
      is_emergency: a.is_emergency,
      published_at: a.published_at
    }
  end

  def news_admin(a) do
    news(%{a | translations: []})
    |> Map.merge(%{
      status: a.status,
      translations:
        if(Ecto.assoc_loaded?(a.translations),
          do: Enum.map(a.translations, &%{language: &1.language, title: &1.title, body: &1.body}),
          else: []
        )
    })
  end

  # ------------------------------------------------------------------ rewards

  def point_event(e),
    do: %{
      id: e.id,
      action: e.action,
      points: e.points,
      ref_type: e.ref_type,
      ref_id: e.ref_id,
      day: e.day,
      inserted_at: e.inserted_at
    }

  def leaderboard_row(r, me_id) do
    %{
      user_id: r.id,
      name: User.display_name(r),
      user: user_card(r),
      avatar_url: Storage.url(r.avatar_key),
      city: r.city,
      score: r.score,
      rank: r.rank,
      is_me: r.id == me_id,
      breakdown: %{
        referrals: r.referrals,
        referral_places: r.referral_places,
        own_places: r.own_places,
        active_days: r.active_days,
        referral_active_days: r.referral_active_days
      }
    }
  end

  def suggestion(s), do: %{id: s.id, topic: s.topic, body: s.body, inserted_at: s.inserted_at}

  def point_rule(r),
    do: %{
      id: r.id,
      action: r.action,
      points: r.points,
      frequency: r.frequency,
      active: r.active,
      conditions: r.conditions
    }

  # ------------------------------------------------------------------ admin

  def admin(a, permissions \\ nil) do
    # Ranges (docs/moderation.md): `scope` global|area and its districts/states as `areas`.
    a = SosBharat.Repo.preload(a, :grants)

    %{
      id: a.id,
      email: a.email,
      name: a.name,
      phone: a.phone,
      status: a.status,
      role:
        if(Ecto.assoc_loaded?(a.role) and a.role,
          do: %{id: a.role.id, name: a.role.name},
          else: nil
        ),
      totp_enabled: a.totp_enabled,
      last_login_at: a.last_login_at,
      setup_pending: not is_nil(a.setup_token_hash),
      scope: a.scope,
      areas: Enum.map(a.grants, &SosBharat.Moderation.Grant.to_area/1),
      permissions: permissions,
      inserted_at: a.inserted_at
    }
  end

  def role(r),
    do: %{
      id: r.id,
      name: r.name,
      permissions:
        if(Ecto.assoc_loaded?(r.role_permissions),
          do: Enum.map(r.role_permissions, & &1.permission),
          else: []
        )
    }

  def audit(a),
    do: %{
      id: a.id,
      actor_type: a.actor_type,
      actor_id: a.actor_id,
      action: a.action,
      target_type: a.target_type,
      target_id: a.target_id,
      meta: a.meta,
      ip: a.ip,
      inserted_at: a.inserted_at
    }

  def report(r) do
    %{
      id: r.id,
      reason: r.reason,
      status: r.status,
      resolution: r.resolution,
      resolved_at: r.resolved_at,
      # A community moderator's handling (docs/moderation.md).
      resolved_by_moderator: not is_nil(r.resolved_by_user_id),
      escalated_at: r.escalated_at,
      inserted_at: r.inserted_at,
      reporter: if(Ecto.assoc_loaded?(r.reporter), do: user_summary(r.reporter), else: nil),
      post: if(Ecto.assoc_loaded?(r.post) and r.post, do: post(r.post), else: nil)
    }
  end

  def admin_user(u), do: Map.merge(user_private(u), %{last_seen_at: u.last_seen_at})

  def admin_post(p),
    do:
      Map.merge(post(p), %{
        reports_count: p.reports_count,
        location: Geo.to_map(p.geo),
        review_reason: p.review_reason
      })

  # ---------------------------------------------------------------- community moderation

  def mod_action(%SosBharat.Moderation.Action{} = a) do
    %{
      id: a.id,
      action: a.action,
      rank: a.rank,
      # The acting moderator's grant, so a higher rank can flag them.
      grant_id: a.grant_id,
      target_type: a.target_type,
      target_id: a.target_id,
      state: a.state,
      district_code: a.district_code,
      reason: a.reason,
      meta: a.meta,
      moderator: if(Ecto.assoc_loaded?(a.user), do: user_summary(a.user), else: nil),
      reversed: not is_nil(a.reversed_at),
      reversed_at: a.reversed_at,
      reverse_reason: a.reverse_reason,
      inserted_at: a.inserted_at
    }
  end

  @doc "Admin view of a community moderator: the grant, its holder and 30-day stats."
  def moderator(%{grant: g} = row) do
    SosBharat.Moderation.grant_view(g)
    |> Map.merge(%{
      user:
        if(Ecto.assoc_loaded?(g.user) and g.user,
          do:
            Map.merge(user_summary(g.user), %{
              points: g.user.points,
              mod_promotion_blocked: g.user.mod_promotion_blocked
            }),
          else: nil
        ),
      granted_by_admin_id: g.granted_by_admin_id,
      inserted_at: g.inserted_at,
      actions_30d: row.actions_30d,
      reversed_30d: row.reversed_30d,
      flags: row.flags
    })
  end

  def nomination(%SosBharat.Moderation.Nomination{} = n) do
    %{
      id: n.id,
      rank: n.rank,
      state: n.state,
      district_code: n.district_code,
      points: n.points,
      status: n.status,
      note: n.note,
      decided_at: n.decided_at,
      inserted_at: n.inserted_at,
      user: if(Ecto.assoc_loaded?(n.user), do: user_summary(n.user), else: nil)
    }
  end
end
