defmodule SosBharat.Commerce do
  @moduledoc """
  Local commerce (docs/api.md §5): shops, catalog sections and items, nearby search, cart
  quotes, orders with a status machine, reviews and shop stats.

  Money is integer paise. The server recomputes every price from the current catalog.
  """
  import Ecto.Query

  alias SosBharat.{AuditLog, Clock, Media, Notifications, Pagination, Phone, Policy, Repo}
  alias SosBharat.Accounts.User
  alias SosBharat.Commerce.{CatalogItem, CatalogSection, Order, Quote, Shop, ShopReview}

  @max_items 300
  @max_sections 30
  @max_open_per_shop 3
  @max_lines 50

  # ------------------------------------------------------------------ shops

  @doc "A public shop by id or slug (active only)."
  def get_public_shop(id_or_slug) do
    query =
      case Integer.parse(to_string(id_or_slug)) do
        {id, ""} -> from(s in Shop, where: s.id == ^id)
        _ -> from(s in Shop, where: s.slug == ^to_string(id_or_slug))
      end

    case Repo.one(from s in query, where: s.status == "active", preload: :user) do
      nil -> {:error, :not_found}
      shop -> {:ok, shop}
    end
  end

  def my_shop(%User{id: uid}),
    do: Repo.one(from s in Shop, where: s.user_id == ^uid, preload: :user)

  def shop_summary(user_id) do
    Repo.one(
      from s in Shop,
        where: s.user_id == ^user_id and s.status == "active",
        select: %{id: s.id, slug: s.slug, name: s.name, category: s.category}
    )
  end

  @doc "Shop page: the shop, its sections, active items (in stock first) and recent reviews."
  def shop_page(%Shop{} = shop) do
    sections =
      Repo.all(
        from c in CatalogSection, where: c.shop_id == ^shop.id, order_by: [c.position, c.id]
      )

    items =
      Repo.all(
        from i in CatalogItem,
          where: i.shop_id == ^shop.id and i.status == "active",
          order_by: [desc: i.in_stock, asc: i.position, asc: i.id]
      )

    reviews =
      Repo.all(
        from r in ShopReview,
          join: u in User,
          on: u.id == r.buyer_id,
          where: r.shop_id == ^shop.id,
          order_by: [desc: r.id],
          limit: 5,
          select: %{rating: r.rating, text: r.text, user: u, inserted_at: r.inserted_at}
      )

    %{shop: shop, sections: sections, items: items, reviews: reviews}
  end

  @doc """
  Creates or updates my shop (`lat`/`lng` required on create). Returns `{:ok, shop,
  volunteer_place}`; `volunteer_place` is nil unless `also_volunteer_here` was sent.
  """
  def upsert_shop(%User{} = user, params) do
    with :ok <- Policy.authorize(:use_community, user, nil),
         {:ok, whatsapp} <- optional_phone(params["whatsapp"]),
         {:ok, images} <- shop_images(user, params) do
      shop = my_shop(user)
      new? = is_nil(shop)
      shop = shop || %Shop{user_id: user.id}

      cs =
        shop
        |> Shop.changeset(params)
        |> Ecto.Changeset.change(images)
        |> then(
          &if(Map.has_key?(params, "whatsapp"),
            do: Ecto.Changeset.put_change(&1, :whatsapp, whatsapp),
            else: &1
          )
        )
        |> Shop.validate_orders_whatsapp(params)
        |> put_geo(params, new?)
        |> then(
          &if(new?,
            do: Ecto.Changeset.put_change(&1, :slug, new_slug(params["name"], user.id)),
            else: &1
          )
        )

      also? = params["also_volunteer_here"] in [true, "true"]

      Repo.transaction(fn ->
        case Repo.insert_or_update(cs) do
          {:ok, shop} -> {shop, if(also?, do: volunteer_here(user, shop))}
          {:error, cs} -> Repo.rollback(cs)
        end
      end)
      |> case do
        {:ok, {shop, place_result}} ->
          if new?, do: AuditLog.record({:user, user.id}, "shop.created", {:shop, shop.id})
          sync_post_whatsapp(shop)
          SosBharat.Safety.award_place(user, place_result)
          {:ok, Repo.preload(shop, :user, force: true), volunteer_result(place_result)}

        error ->
          error
      end
    end
  end

  # A volunteer place at the shop, by the normal place rules. Never fails the shop save.
  defp volunteer_here(user, shop) do
    name = String.slice(shop.name, 0, 93) <> " (shop)"
    SosBharat.Safety.insert_volunteer_place(user, shop.geo, name)
  end

  defp volunteer_result(nil), do: nil
  defp volunteer_result({:ok, place}), do: %{created: true, place_id: place.id}
  defp volunteer_result({:error, {:rule, code}}), do: %{created: false, code: code}
  defp volunteer_result({:error, _cs}), do: %{created: false, code: "validation_failed"}

  defp optional_phone(nil), do: {:ok, nil}
  defp optional_phone(""), do: {:ok, nil}

  defp optional_phone(p) do
    case Phone.normalize(p) do
      {:ok, p} -> {:ok, p}
      :error -> {:error, {:validation, %{whatsapp: ["is not a valid phone number"]}}}
    end
  end

  defp shop_images(user, params) do
    Enum.reduce_while(
      [{"logo_upload_id", :logo_key}, {"cover_upload_id", :cover_key}],
      {:ok, %{}},
      fn {param, field}, {:ok, acc} ->
        case params[param] do
          nil ->
            {:cont, {:ok, acc}}

          id ->
            case Media.consume_upload(user, id, ["shop"]) do
              {:ok, u} -> {:cont, {:ok, Map.put(acc, field, u.key)}}
              error -> {:halt, error}
            end
        end
      end
    )
  end

  defp put_geo(cs, params, new?) do
    case SosBharat.Geo.parse(params) do
      {:ok, geo} -> Ecto.Changeset.put_change(cs, :geo, geo)
      :none when new? -> Ecto.Changeset.add_error(cs, :lat, "lat and lng are required")
      :none -> cs
      :error -> Ecto.Changeset.add_error(cs, :lat, "lat/lng are invalid")
    end
  end

  defp new_slug(name, user_id) do
    base =
      name
      |> to_string()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")
      |> String.slice(0, 60)

    base = if base == "", do: "shop", else: base
    if Repo.exists?(from s in Shop, where: s.slug == ^base), do: "#{base}-#{user_id}", else: base
  end

  def set_shop_status(%Shop{} = shop, params) do
    shop
    |> Ecto.Changeset.cast(params, [:is_paused, :accepting_orders])
    |> Shop.validate_orders_whatsapp(params)
    |> Repo.update()
    |> case do
      {:ok, shop} ->
        sync_post_whatsapp(shop)
        {:ok, shop}

      error ->
        error
    end
  end

  # Business and offer posts carry the shop's number as non-owners may see it (§5.1), kept in
  # step whenever the shop changes, so feeds and search need no join.
  defp sync_post_whatsapp(%Shop{} = shop) do
    w = Shop.public_whatsapp(shop)

    from(p in SosBharat.Community.Post,
      where: p.shop_id == ^shop.id and p.kind in ["business", "offer"],
      where: fragment("? IS DISTINCT FROM ?", p.whatsapp, ^w)
    )
    |> Repo.update_all(set: [whatsapp: w])
  end

  @doc "Deletes my shop with its catalog. Orders keep a snapshot. Refused while orders are open."
  def delete_shop(%Shop{} = shop) do
    if Repo.exists?(
         from o in Order, where: o.shop_id == ^shop.id and o.status not in ^Order.final_statuses()
       ) do
      {:error, {:conflict, "open_orders", "Finish or cancel the open orders first."}}
    else
      Repo.delete(shop)
    end
  end

  # ------------------------------------------------------------------ nearby

  # KNN (`geo <-> point`, sphere distance) on the partial GiST index of active shops; the
  # distance it returns is also the keyset cursor, so pages follow the index order.
  @nearby_sql """
  SELECT s.id, s.geo <-> ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography AS d
  FROM shops s
  WHERE s.status = 'active'
    AND ST_DWithin(s.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, $3)
    AND ($4::text IS NULL OR s.category = $4::text)
    AND ($5::text IS NULL OR s.name_norm LIKE $5::text OR s.search @@ to_tsquery('simple', $10::text))
    AND (NOT $6::boolean OR (s.does_delivery AND
         ST_DWithin(s.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, s.delivery_range_m)))
    AND ($7::float8 IS NULL
         OR (s.geo <-> ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography) > $7::float8
         OR ((s.geo <-> ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography) = $7::float8 AND s.id > $8::bigint))
  ORDER BY s.geo <-> ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, s.id
  LIMIT $9
  """

  @doc false
  def nearby_sql, do: @nearby_sql

  @doc """
  Shops near a point, nearest first. `open_now=true` is applied to each page after the
  distance query, so such pages may hold fewer than `limit` rows (follow `next_cursor`).
  """
  # sobelow_skip ["SQL.Query"]
  def nearby(params) do
    radius = clamp(int_param(params["radius_m"], 20_000), 500, 50_000)
    limit = Pagination.limit(params)

    with {:ok, %Geo.Point{coordinates: {lng, lat}}} <- required_point(params),
         {:ok, cursor} <- Pagination.decode(params["cursor"]),
         {:ok, {after_d, after_id}} <- nearby_cursor(cursor) do
      qn =
        params["q"]
        |> blank()
        |> then(&(&1 && SosBharat.Search.Synonyms.normalize(String.slice(&1, 0, 50))))

      qn = if qn in [nil, ""], do: nil, else: qn
      like = qn && "%" <> qn <> "%"
      delivers? = params["delivers_to_me"] in [true, "true", "1"]

      %{rows: rows} =
        Repo.query!(@nearby_sql, [
          lng,
          lat,
          radius * 1.0,
          blank(params["category"]),
          like,
          delivers?,
          after_d,
          after_id,
          limit + 1,
          qn && SosBharat.Search.tsquery(qn)
        ])

      {:ok, rows, next} = Pagination.page(rows, limit, fn [id, d] -> [d, id] end)

      shops =
        Repo.all(from s in Shop, where: s.id in ^Enum.map(rows, &hd/1)) |> Map.new(&{&1.id, &1})

      now = Clock.now()

      cards =
        rows
        |> Enum.map(fn [id, d] -> shop_card_data(shops[id], d, now) end)
        |> Enum.filter(&(params["open_now"] not in [true, "true", "1"] or &1.is_open_now))

      {:ok, cards, next}
    end
  end

  @doc "Card data for a shop `distance` metres away: delivery, quote preview, open now."
  def shop_card_data(%Shop{} = shop, distance, now) do
    distance = round(distance)
    in_range? = shop.does_delivery and distance <= shop.delivery_range_m
    preview = if in_range?, do: Quote.preview(shop.delivery_charge, distance)

    %{
      shop: shop,
      distance_m: distance,
      delivers_here: in_range? and not is_nil(preview),
      delivery_quote_preview: preview,
      is_open_now: Shop.open_now?(shop, now)
    }
  end

  defp nearby_cursor(nil), do: {:ok, {nil, nil}}
  defp nearby_cursor([d, id]) when is_number(d) and is_integer(id), do: {:ok, {d * 1.0, id}}
  defp nearby_cursor(_), do: {:error, :bad_cursor}

  defp required_point(params) do
    case SosBharat.Geo.parse(params) do
      {:ok, p} -> {:ok, p}
      _ -> {:error, {:validation, %{lat: ["lat and lng are required"]}}}
    end
  end

  defp blank(nil), do: nil

  defp blank(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      t -> t
    end
  end

  defp blank(_), do: nil

  defp int_param(nil, default), do: default
  defp int_param(n, _) when is_integer(n), do: n

  defp int_param(s, default) do
    case Integer.parse(to_string(s)) do
      {n, ""} -> n
      _ -> default
    end
  end

  defp clamp(n, lo, hi), do: n |> max(lo) |> min(hi)

  # ------------------------------------------------------------------ sections

  def list_sections(%Shop{id: sid}),
    do: Repo.all(from c in CatalogSection, where: c.shop_id == ^sid, order_by: [c.position, c.id])

  def get_section(id), do: Repo.get(CatalogSection, int(id) || 0)

  def create_section(%Shop{id: sid}, params) do
    if Repo.aggregate(from(c in CatalogSection, where: c.shop_id == ^sid), :count) >=
         @max_sections do
      {:error, {:unprocessable, "section_limit", "At most #{@max_sections} sections."}}
    else
      %CatalogSection{shop_id: sid} |> CatalogSection.changeset(params) |> Repo.insert()
    end
  end

  def update_section(%CatalogSection{} = s, params),
    do: s |> CatalogSection.changeset(params) |> Repo.update()

  def delete_section(%CatalogSection{} = s), do: Repo.delete(s)

  def reorder_sections(%Shop{id: sid} = shop, ids) do
    with :ok <- reorder(CatalogSection, sid, ids), do: {:ok, list_sections(shop)}
  end

  # ------------------------------------------------------------------ items

  def list_items(%Shop{id: sid}),
    do: Repo.all(from i in CatalogItem, where: i.shop_id == ^sid, order_by: [i.position, i.id])

  def get_item(id), do: Repo.get(CatalogItem, int(id) || 0)

  def create_item(%Shop{id: sid} = shop, %User{} = user, params) do
    if Repo.aggregate(from(i in CatalogItem, where: i.shop_id == ^sid), :count) >= @max_items do
      {:error, {:unprocessable, "catalog_limit", "At most #{@max_items} items per shop."}}
    else
      with {:ok, extra} <- item_refs(shop, user, params) do
        %CatalogItem{shop_id: sid}
        |> CatalogItem.changeset(params)
        |> Ecto.Changeset.change(extra)
        |> Repo.insert()
      end
    end
  end

  def update_item(%CatalogItem{} = item, %Shop{} = shop, %User{} = user, params) do
    with {:ok, extra} <- item_refs(shop, user, params) do
      item |> CatalogItem.changeset(params) |> Ecto.Changeset.change(extra) |> Repo.update()
    end
  end

  def delete_item(%CatalogItem{} = item), do: Repo.delete(item)

  def set_stock(%CatalogItem{} = item, in_stock) when is_boolean(in_stock),
    do: item |> Ecto.Changeset.change(in_stock: in_stock) |> Repo.update()

  def set_stock(_item, _), do: {:error, {:validation, %{in_stock: ["must be true or false"]}}}

  def reorder_items(%Shop{id: sid} = shop, ids) do
    with :ok <- reorder(CatalogItem, sid, ids), do: {:ok, list_items(shop)}
  end

  # Section (must be mine) and images (completed uploads of mine, ≤ 4).
  defp item_refs(%Shop{id: sid}, user, params) do
    with {:ok, section} <- item_section(sid, params),
         {:ok, images} <- item_images(user, params) do
      {:ok, Map.merge(section, images)}
    end
  end

  defp item_section(sid, params) do
    case Map.fetch(params, "section_id") do
      :error ->
        {:ok, %{}}

      {:ok, nil} ->
        {:ok, %{section_id: nil}}

      {:ok, id} ->
        case get_section(id) do
          %CatalogSection{shop_id: ^sid, id: id} -> {:ok, %{section_id: id}}
          _ -> {:error, {:validation, %{section_id: ["is not one of your sections"]}}}
        end
    end
  end

  defp item_images(user, params) do
    case params["upload_ids"] do
      nil ->
        {:ok, %{}}

      ids when is_list(ids) and length(ids) <= 4 ->
        with {:ok, keys} <- Media.consume_uploads(user, ids, ["catalog", "shop"]),
             do: {:ok, %{image_keys: keys}}

      _ ->
        {:error, {:validation, %{upload_ids: ["at most 4 images"]}}}
    end
  end

  defp reorder(schema, sid, ids) when is_list(ids) do
    ids = Enum.map(ids, &int/1)

    if Enum.all?(ids, &is_integer/1) and length(ids) <= 500 do
      Repo.transaction(fn ->
        ids
        |> Enum.with_index()
        |> Enum.each(fn {id, pos} ->
          from(r in schema, where: r.id == ^id and r.shop_id == ^sid)
          |> Repo.update_all(set: [position: pos])
        end)
      end)

      :ok
    else
      {:error, {:validation, %{ids: ["must be a list of ids"]}}}
    end
  end

  defp reorder(_schema, _sid, _), do: {:error, {:validation, %{ids: ["must be a list of ids"]}}}

  # ------------------------------------------------------------------ quote

  @doc """
  Live cart summary, no side effects: `{subtotal_paise, delivery_charge_paise, total_paise,
  distance_m, problems: [%{code, item_id?}], lines}`. Totals are nil when an item has no price.
  """
  def quote_cart(%Shop{} = shop, params) do
    with {:ok, lines} <- parse_lines(params["items"]),
         {:ok, fulfilment} <- parse_fulfilment(params["fulfilment"]) do
      {:ok, compute(shop, lines, fulfilment, params)}
    end
  end

  defp parse_lines(items) when is_list(items) and items != [] and length(items) <= @max_lines do
    lines =
      Enum.map(items, fn
        %{"catalog_item_id" => id, "qty" => qty} = l
        when is_integer(qty) and qty >= 1 and qty <= 999 ->
          note = l["note"]

          if int(id) && (is_nil(note) or (is_binary(note) and String.length(note) <= 200)),
            do: %{id: int(id), qty: qty, note: note},
            else: :error

        _ ->
          :error
      end)

    cond do
      Enum.member?(lines, :error) ->
        {:error,
         {:validation,
          %{
            items: [
              "each item needs catalog_item_id, qty 1..999 and an optional note ≤ 200 characters"
            ]
          }}}

      length(Enum.uniq_by(lines, & &1.id)) != length(lines) ->
        {:error, {:validation, %{items: ["list each item once"]}}}

      true ->
        {:ok, lines}
    end
  end

  defp parse_lines(_),
    do: {:error, {:validation, %{items: ["must be a list of 1-#{@max_lines} items"]}}}

  defp parse_fulfilment(f) when f in ["delivery", "pickup"], do: {:ok, f}

  defp parse_fulfilment(_),
    do: {:error, {:validation, %{fulfilment: ["must be delivery or pickup"]}}}

  defp compute(shop, lines, fulfilment, params) do
    catalog =
      Repo.all(
        from i in CatalogItem, where: i.shop_id == ^shop.id and i.id in ^Enum.map(lines, & &1.id)
      )
      |> Map.new(&{&1.id, &1})

    {snapshot, problems} =
      Enum.reduce(lines, {[], []}, fn line, {snap, probs} ->
        case catalog[line.id] do
          %CatalogItem{} = i ->
            probs =
              probs
              |> add_if(not CatalogItem.available?(i), %{code: "item_unavailable", item_id: i.id})
              |> add_if(i.max_per_order && line.qty > i.max_per_order, %{
                code: "qty_over_max",
                item_id: i.id
              })
              |> add_if(is_nil(i.price_paise), %{code: "price_on_request", item_id: i.id})

            entry = %{
              "catalog_item_id" => i.id,
              "title" => i.title,
              "unit_label" => i.unit_label,
              "qty" => line.qty,
              "unit_price_paise" => i.price_paise,
              "note" => line.note
            }

            {snap ++ [entry], probs}

          nil ->
            {snap, probs ++ [%{code: "item_unavailable", item_id: line.id}]}
        end
      end)

    subtotal =
      if Enum.all?(snapshot, &is_integer(&1["unit_price_paise"])),
        do: Enum.reduce(snapshot, 0, &(&1["unit_price_paise"] * &1["qty"] + &2))

    {distance, point} = distance_to(shop, params)
    {charge, problems} = delivery(shop, fulfilment, distance, subtotal, problems)

    problems =
      problems
      |> add_if(is_integer(subtotal) and subtotal < shop.min_order_paise, %{
        code: "below_min_order"
      })
      |> add_if(not Shop.takes_orders_now?(shop), %{code: "shop_closed"})

    %{
      subtotal_paise: subtotal,
      delivery_charge_paise: charge,
      total_paise: if(is_integer(subtotal) and is_integer(charge), do: subtotal + charge),
      distance_m: distance,
      problems: problems,
      lines: snapshot,
      point: point,
      fulfilment: fulfilment
    }
  end

  defp delivery(shop, "pickup", _distance, _subtotal, problems),
    do: {0, add_if(problems, not shop.pickup_available, %{code: "pickup_not_offered"})}

  defp delivery(shop, "delivery", distance, subtotal, problems) do
    cond do
      not shop.does_delivery ->
        {nil, problems ++ [%{code: "delivery_not_offered"}]}

      is_nil(distance) ->
        {nil, problems ++ [%{code: "location_required"}]}

      distance > shop.delivery_range_m ->
        {nil, problems ++ [%{code: "out_of_delivery_range"}]}

      true ->
        case Quote.charge(shop.delivery_charge, distance, subtotal) do
          {:ok, paise} -> {paise, problems}
          {:error, :out_of_range} -> {nil, problems ++ [%{code: "out_of_delivery_range"}]}
        end
    end
  end

  defp distance_to(shop, params) do
    case SosBharat.Geo.parse(params) do
      {:ok, point} ->
        %{rows: [[d]]} =
          Repo.query!("SELECT ST_Distance($1::geography, $2::geography)", [shop.geo, point])

        {round(d), point}

      _ ->
        {nil, nil}
    end
  end

  defp add_if(list, true, item), do: list ++ [item]
  defp add_if(list, _, _item), do: list

  # ------------------------------------------------------------------ orders

  # Problems that block an order, in the order they are reported.
  @blocking ~w(shop_closed item_unavailable qty_over_max delivery_not_offered pickup_not_offered
               location_required out_of_delivery_range below_min_order)

  @doc "Places an order. Returns `{:ok, order, :created | :replayed}`."
  def create_order(%User{} = buyer, params, key) do
    case key && Repo.get_by(Order, buyer_id: buyer.id, idempotency_key: key) do
      %Order{} = o ->
        {:ok, o, :replayed}

      nil ->
        with {:ok, shop} <- get_public_shop(params["shop_id"] || ""),
             :ok <-
               check(shop.user_id != buyer.id, "own_shop", "You can't order from your own shop."),
             {:ok, q} <- quote_cart(shop, params),
             :ok <- blocking(q.problems),
             {:ok, payment} <- payment(shop, params["payment_method"]),
             {:ok, address} <- address(q.fulfilment, params["address_text"]),
             {:ok, note} <- buyer_note(params["buyer_note"]) do
          insert_order(buyer, shop, q, payment, address, note, key)
        end
    end
  end

  defp check(true, _code, _msg), do: :ok
  defp check(false, code, msg), do: {:error, {:unprocessable, code, msg}}

  defp blocking(problems) do
    case Enum.find(@blocking, fn code -> Enum.any?(problems, &(&1.code == code)) end) do
      nil ->
        :ok

      "item_unavailable" = code ->
        ids = for %{code: ^code, item_id: id} <- problems, do: id
        {:error, {:unprocessable_with, code, "Some items are not available.", %{item_ids: ids}}}

      "qty_over_max" = code ->
        ids = for %{code: ^code, item_id: id} <- problems, do: id
        {:error, {:unprocessable_with, code, "Too many of some items.", %{item_ids: ids}}}

      code ->
        {:error, {:unprocessable, code, problem_text(code)}}
    end
  end

  defp problem_text("shop_closed"), do: "The shop is not taking orders right now."
  defp problem_text("delivery_not_offered"), do: "This shop doesn't deliver."
  defp problem_text("pickup_not_offered"), do: "This shop doesn't offer pickup."
  defp problem_text("location_required"), do: "Send lat and lng of the delivery address."
  defp problem_text("out_of_delivery_range"), do: "This address is outside the delivery range."
  defp problem_text("below_min_order"), do: "The order is below the shop's minimum."

  defp payment(%Shop{accepts_cash: true}, "cash"), do: {:ok, "cash"}
  defp payment(%Shop{upi_id: upi}, "upi") when is_binary(upi), do: {:ok, "upi"}

  defp payment(_shop, m) when m in ["cash", "upi"],
    do:
      {:error,
       {:unprocessable, "payment_not_accepted", "The shop doesn't accept this payment method."}}

  defp payment(_shop, _), do: {:error, {:validation, %{payment_method: ["must be cash or upi"]}}}

  defp address("pickup", _), do: {:ok, nil}

  defp address("delivery", a) when is_binary(a) do
    a = String.trim(a)
    if String.length(a) in 3..300, do: {:ok, a}, else: address("delivery", nil)
  end

  defp address("delivery", _),
    do: {:error, {:validation, %{address_text: ["is required for delivery (3-300 characters)"]}}}

  defp buyer_note(nil), do: {:ok, nil}
  defp buyer_note(n) when is_binary(n) and byte_size(n) <= 500, do: {:ok, n}
  defp buyer_note(_), do: {:error, {:validation, %{buyer_note: ["at most 500 characters"]}}}

  defp insert_order(buyer, shop, q, payment, address, note, key) do
    now = Clock.now()

    result =
      Repo.transaction(fn ->
        SosBharat.Safety.lock_user(buyer.id, "order")

        if key && Repo.get_by(Order, buyer_id: buyer.id, idempotency_key: key),
          do:
            Repo.rollback(
              {:replayed, Repo.get_by(Order, buyer_id: buyer.id, idempotency_key: key)}
            )

        open =
          Repo.aggregate(
            from(o in Order,
              where:
                o.buyer_id == ^buyer.id and o.shop_id == ^shop.id and
                  o.status not in ^Order.final_statuses()
            ),
            :count
          )

        if open >= @max_open_per_shop,
          do:
            Repo.rollback(
              {:limit, "too_many_open_orders",
               "You already have #{@max_open_per_shop} open orders at this shop."}
            )

        with {:error, e} <- hourly_limit(buyer.id, now), do: Repo.rollback(e)

        %{rows: [[id]]} = Repo.query!("SELECT nextval(pg_get_serial_sequence('orders', 'id'))")

        order =
          Repo.insert!(%Order{
            id: id,
            number: order_number(id, now),
            buyer_id: buyer.id,
            shop_id: shop.id,
            seller_id: shop.user_id,
            shop_name: shop.name,
            items: q.lines,
            fulfilment: q.fulfilment,
            delivery_address_text: address,
            delivery_geo: if(q.fulfilment == "delivery", do: q.point),
            distance_m: q.distance_m,
            subtotal_paise: q.subtotal_paise,
            delivery_charge_paise: q.delivery_charge_paise,
            total_paise: q.total_paise,
            payment_method: payment,
            buyer_note: note,
            status: "placed",
            status_history: [
              %{"status" => "placed", "at" => DateTime.to_iso8601(now), "by" => "buyer"}
            ],
            idempotency_key: key
          })

        from(s in Shop, where: s.id == ^shop.id) |> Repo.update_all(inc: [orders_count: 1])
        order
      end)

    case result do
      {:ok, order} ->
        notify_shop(
          order,
          "New order #{order.number}",
          "#{buyer.name || "A customer"} placed an order"
        )

        {:ok, order, :created}

      {:error, {:replayed, o}} ->
        {:ok, o, :replayed}

      {:error, {:limit, code, msg}} ->
        {:error, {:limit, code, msg}}

      {:error, {:rate_limited, ms}} ->
        {:error, {:rate_limited, ms}}

      error ->
        error
    end
  end

  # Placed orders (not attempts) per buyer per window: `config :rate_limits, orders: {n, ms}`.
  defp hourly_limit(buyer_id, now) do
    {limit, scale_ms} = Keyword.fetch!(Application.fetch_env!(:sos_bharat, :rate_limits), :orders)
    since = DateTime.add(now, -scale_ms, :millisecond)

    recent =
      Repo.all(
        from o in Order,
          where: o.buyer_id == ^buyer_id and o.inserted_at > ^since,
          order_by: [desc: o.inserted_at],
          limit: ^limit,
          select: o.inserted_at
      )

    if SosBharat.RateLimit.enabled?() and length(recent) >= limit do
      oldest = List.last(recent)

      {:error,
       {:rate_limited,
        max(DateTime.diff(DateTime.add(oldest, scale_ms, :millisecond), now, :millisecond), 1000)}}
    else
      :ok
    end
  end

  @doc "`SB-<yy>-<6 digits>` (more digits past a million)."
  def order_number(id, at \\ DateTime.utc_now()),
    do:
      "SB-#{Calendar.strftime(DateTime.add(at, 19_800), "%y")}-#{String.pad_leading(Integer.to_string(id), 6, "0")}"

  @doc "UPI deep link for an order (`nil` unless paid by UPI with a known total)."
  def upi_link(%Order{payment_method: "upi", total_paise: total} = o, %Shop{upi_id: pa, name: pn})
      when is_integer(total) and is_binary(pa) do
    query =
      URI.encode_query(%{
        "pa" => pa,
        "pn" => pn,
        "am" => :erlang.float_to_binary(total / 100, decimals: 2),
        "cu" => "INR",
        "tn" => o.number
      })

    "upi://pay?" <> query
  end

  def upi_link(_order, _shop), do: nil

  def get_order(id) do
    case int(id) && Repo.get(Order, int(id)) do
      %Order{} = o -> {:ok, Repo.preload(o, [:buyer, :review, shop: :user])}
      _ -> {:error, :not_found}
    end
  end

  def list_orders(%User{} = user, params),
    do: Pagination.by_id_desc(orders_query(user, params), params)

  @doc false
  def orders_query(%User{id: uid}, params) do
    q =
      case params["role"] do
        "shop" -> from o in Order, where: o.seller_id == ^uid
        _ -> from o in Order, where: o.buyer_id == ^uid
      end

    q =
      case blank(params["status"]) do
        nil -> q
        s -> from o in q, where: o.status in ^String.split(s, ",", trim: true)
      end

    from(o in q, preload: [:buyer, :review, shop: :user])
  end

  # role => from-status => allowed next statuses
  @transitions %{
    shop: %{
      "placed" => ~w(accepted rejected),
      "accepted" => ~w(preparing out_for_delivery ready_for_pickup cancelled_by_shop),
      "preparing" => ~w(out_for_delivery ready_for_pickup cancelled_by_shop),
      "out_for_delivery" => ~w(delivered),
      "ready_for_pickup" => ~w(picked_up)
    },
    buyer: %{"placed" => ~w(cancelled_by_buyer)}
  }

  @delivery_only ~w(out_for_delivery delivered)
  @pickup_only ~w(ready_for_pickup picked_up)

  def transitions, do: @transitions

  @doc "Moves an order to `status` as its buyer or shop owner (policy checked by the caller)."
  def transition(%Order{} = order, %User{id: uid}, status, reason \\ nil) do
    role = if order.seller_id == uid, do: :shop, else: :buyer
    allowed = get_in(@transitions, [role, order.status]) || []

    cond do
      status not in Order.statuses() ->
        {:error, {:validation, %{status: ["is not a valid status"]}}}

      status not in allowed ->
        {:error,
         {:conflict, "invalid_transition",
          "#{order.status} → #{status} is not allowed for the #{role}."}}

      (status in @delivery_only and order.fulfilment != "delivery") or
          (status in @pickup_only and order.fulfilment != "pickup") ->
        {:error, {:conflict, "invalid_transition", "This is a #{order.fulfilment} order."}}

      status == "cancelled_by_shop" and blank(reason) == nil ->
        {:error, {:validation, %{reason: ["is required when the shop cancels"]}}}

      true ->
        do_transition(order, role, status, blank(reason))
    end
  end

  defp do_transition(order, role, status, reason) do
    now = Clock.now()
    entry = %{"status" => status, "at" => DateTime.to_iso8601(now), "by" => Atom.to_string(role)}
    reason = if reason, do: String.slice(reason, 0, 300)

    {n, _} =
      from(o in Order,
        where: o.id == ^order.id and o.status == ^order.status,
        update: [
          set: [
            status: ^status,
            updated_at: ^now,
            cancel_reason: ^(reason || order.cancel_reason),
            status_history: fragment("? || jsonb_build_array(?::jsonb)", o.status_history, ^entry)
          ]
        ]
      )
      |> Repo.update_all([])

    if n == 1 do
      {:ok, order} = get_order(order.id)
      text = "Order #{order.number} is #{String.replace(status, "_", " ")}"

      if role == :shop,
        do: notify_buyer(order, order.shop_name, text),
        else:
          notify_shop(order, "Order #{order.number} cancelled", "The buyer cancelled the order")

      {:ok, order}
    else
      {:error, {:conflict, "invalid_transition", "The order changed; reload it."}}
    end
  end

  defp notify_shop(%Order{seller_id: nil}, _t, _b), do: :ok

  defp notify_shop(%Order{} = o, title, body) do
    data = %{type: "order", order_id: o.id, role: "shop", route: "/shop/orders/#{o.id}"}

    Notifications.broadcast(
      o.seller_id,
      "order_update",
      Map.merge(data, %{status: o.status, number: o.number})
    )

    Notifications.push(o.seller_id, title, body, data, channel: "orders")
  end

  defp notify_buyer(%Order{} = o, title, body) do
    data = %{type: "order", order_id: o.id, role: "buyer", route: "/orders/#{o.id}"}

    Notifications.broadcast(
      o.buyer_id,
      "order_update",
      Map.merge(data, %{status: o.status, number: o.number})
    )

    Notifications.push(o.buyer_id, title, body, data)
  end

  # ------------------------------------------------------------------ reviews

  def review(%Order{} = order, %User{} = buyer, params) do
    cond do
      order.status not in ["delivered", "picked_up"] ->
        {:error,
         {:conflict, "order_not_completed", "Review after the order is delivered or picked up."}}

      is_nil(order.shop_id) ->
        {:error, :not_found}

      true ->
        Repo.transaction(fn ->
          review =
            %ShopReview{shop_id: order.shop_id, order_id: order.id, buyer_id: buyer.id}
            |> ShopReview.changeset(params)
            |> Repo.insert()
            |> case do
              {:ok, r} -> r
              {:error, cs} -> Repo.rollback(cs)
            end

          Repo.query!(
            """
            UPDATE shops SET rating_count = r.n, rating_avg = r.avg
            FROM (SELECT count(*) AS n, round(avg(rating)::numeric, 2)::float8 AS avg
                  FROM shop_reviews WHERE shop_id = $1) r
            WHERE shops.id = $1
            """,
            [order.shop_id]
          )

          review
        end)
    end
  end

  # ------------------------------------------------------------------ stats

  @doc "Orders by status, revenue (completed orders with known totals) and top items in [from, to)."
  def stats(%Shop{id: sid}, params) do
    to = parse_date(params["to"]) || Clock.today_ist()
    from_d = parse_date(params["from"]) || Date.add(to, -29)

    if Date.diff(to, from_d) < 0 or Date.diff(to, from_d) > 366 do
      {:error, {:validation, %{from: ["must be before to, at most a year apart"]}}}
    else
      start = Clock.ist_day_start_utc(from_d)
      stop = Clock.ist_day_start_utc(Date.add(to, 1))

      orders =
        Repo.all(
          from o in Order,
            where: o.shop_id == ^sid and o.inserted_at >= ^start and o.inserted_at < ^stop,
            select: %{status: o.status, total: o.total_paise, items: o.items},
            limit: 10_000
        )

      completed = Enum.filter(orders, &(&1.status in ["delivered", "picked_up"]))

      top =
        completed
        |> Enum.flat_map(& &1.items)
        |> Enum.group_by(& &1["catalog_item_id"])
        |> Enum.map(fn {id, lines} ->
          %{
            catalog_item_id: id,
            title: hd(lines)["title"],
            qty: Enum.sum(Enum.map(lines, & &1["qty"]))
          }
        end)
        |> Enum.sort_by(& &1.qty, :desc)
        |> Enum.take(10)

      {:ok,
       %{
         from: from_d,
         to: to,
         orders: length(orders),
         by_status: Enum.frequencies_by(orders, & &1.status),
         completed: length(completed),
         revenue_paise:
           completed |> Enum.map(& &1.total) |> Enum.filter(&is_integer/1) |> Enum.sum(),
         top_items: top
       }}
    end
  end

  defp parse_date(nil), do: nil

  defp parse_date(s) do
    case Date.from_iso8601(to_string(s)) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  # ------------------------------------------------------------------ admin

  def admin_list_shops(params, admin \\ nil) do
    q = from(s in Shop, preload: :user)
    q = if s = blank(params["status"]), do: from(x in q, where: x.status == ^s), else: q
    q = if c = blank(params["category"]), do: from(x in q, where: x.category == ^c), else: q

    q =
      if t = blank(params["q"]),
        do:
          from(x in q,
            where:
              fragment(
                "name_norm LIKE ?",
                ^("%" <> SosBharat.Search.Synonyms.normalize(t) <> "%")
              )
          ),
        else: q

    q |> SosBharat.Moderation.Scope.apply(:shops, admin) |> Pagination.by_id_desc(params)
  end

  def admin_get_shop(id), do: Repo.get(Shop, int(id) || 0) |> Repo.preload(:user)

  def admin_moderate_shop(actor, %Shop{} = shop, params) do
    with {:ok, shop} <- shop |> Shop.admin_changeset(params) |> Repo.update() do
      AuditLog.record({:admin, actor.id}, "shop.moderated", {:shop, shop.id}, %{
        status: shop.status,
        reason: params["reason"]
      })

      {:ok, shop}
    end
  end

  def admin_list_orders(params, admin \\ nil) do
    q = from(o in Order, preload: [:buyer, :review, shop: :user])
    q = if s = blank(params["status"]), do: from(x in q, where: x.status == ^s), else: q
    q = if id = int(params["shop_id"]), do: from(x in q, where: x.shop_id == ^id), else: q
    q = if id = int(params["buyer_id"]), do: from(x in q, where: x.buyer_id == ^id), else: q
    q |> SosBharat.Moderation.Scope.apply(:orders, admin) |> Pagination.by_id_desc(params)
  end

  # ------------------------------------------------------------------ helpers

  defp int(n) when is_integer(n), do: n

  defp int(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp int(_), do: nil
end
