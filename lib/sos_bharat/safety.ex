defmodule SosBharat.Safety do
  @moduledoc """
  Emergency contacts, volunteer places, the anonymised volunteer radar and trust stats.
  The SOS lifecycle itself is in `SosBharat.Safety.Sos`.
  """
  import Ecto.Query
  alias SosBharat.{AuditLog, Cache, Geo, Notifications, Repo, Rewards}
  alias SosBharat.Accounts.User
  alias SosBharat.Safety.{EmergencyContact, Place, Responder, SosEvent}

  @max_contacts 10
  @max_places 3
  @min_place_distance_m 500

  # ------------------------------------------------------------------ contacts

  def list_contacts(%User{id: id}) do
    Repo.all(
      from c in EmergencyContact,
        where: c.user_id == ^id,
        order_by: [desc: c.is_primary, asc: c.priority, asc: c.id],
        preload: [:contact_user]
    )
  end

  def get_contact(%User{id: uid}, id) do
    case Repo.get(EmergencyContact, id) do
      %EmergencyContact{user_id: ^uid} = c -> {:ok, Repo.preload(c, :contact_user)}
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Adds an emergency contact by `phone` or by `sos_id` (exactly one, §6.2). By SOS ID the
  contact's phone is stored for SMS alerts but never shown unless they share it.
  """
  def create_contact(%User{} = user, attrs) do
    case {blank(attrs["sos_id"]), blank(attrs["phone"])} do
      {nil, nil} ->
        {:error, {:validation, %{phone: ["send phone or sos_id"]}}}

      {code, phone} when not is_nil(code) and not is_nil(phone) ->
        {:error, {:validation, %{sos_id: ["send either phone or sos_id, not both"]}}}

      {nil, _phone} ->
        insert_contact(user, Map.put(attrs, "added_via", "phone"))

      {code, nil} ->
        with {:ok, target} <- SosBharat.Accounts.lookup_sos_id(user, code) do
          if target.id == user.id do
            {:error, {:unprocessable, "own_sos_id", "You can't add yourself."}}
          else
            attrs
            |> Map.put("phone", target.phone)
            |> Map.put("added_via", "sos_id")
            |> Map.put_new("name", User.display_name(target))
            |> then(&insert_contact(user, &1))
          end
        end
    end
  end

  defp blank(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: v)
  defp blank(_), do: nil

  defp insert_contact(%User{} = user, attrs) do
    cs =
      %EmergencyContact{user_id: user.id, added_via: attrs["added_via"]}
      |> EmergencyContact.changeset(attrs)

    phone = Ecto.Changeset.get_field(cs, :phone)

    cond do
      cs.valid? and phone == user.phone ->
        {:error, {:unprocessable, "own_phone", "You can't add your own number."}}

      Repo.aggregate(from(c in EmergencyContact, where: c.user_id == ^user.id), :count) >=
          @max_contacts ->
        {:error,
         {:unprocessable, "contact_limit", "At most #{@max_contacts} emergency contacts."}}

      true ->
        contact_user = cs.valid? && Repo.get_by(User, phone: phone)
        cs = Ecto.Changeset.put_change(cs, :contact_user_id, contact_user && contact_user.id)

        Repo.transaction(fn ->
          case Repo.insert(cs) do
            {:ok, contact} ->
              if contact.is_primary, do: unset_other_primary(contact)
              contact

            {:error, cs} ->
              Repo.rollback(cs)
          end
        end)
        |> tap(fn
          {:ok, %EmergencyContact{contact_user_id: cid} = c} when not is_nil(cid) ->
            notify_contact_request(user, c)

          _ ->
            :ok
        end)
        |> case do
          {:ok, c} -> {:ok, Repo.preload(c, :contact_user)}
          error -> error
        end
    end
  end

  defp notify_contact_request(%User{} = owner, %EmergencyContact{} = c) do
    # Name and SOS ID only, never the phone (§6.2).
    payload = %{
      id: c.id,
      from: %{
        id: owner.id,
        name: owner.name,
        display_name: User.display_name(owner),
        sos_id: SosBharat.Accounts.SosId.format(owner.sos_id)
      }
    }

    Notifications.broadcast(c.contact_user_id, "contact_request", payload)

    Notifications.push(
      c.contact_user_id,
      "Emergency contact",
      "#{owner.name || "Someone"} added you as an emergency contact",
      %{type: "contact_request", contact_id: c.id, route: "/contact-requests"}
    )
  end

  defp unset_other_primary(%EmergencyContact{} = c) do
    from(o in EmergencyContact, where: o.user_id == ^c.user_id and o.id != ^c.id)
    |> Repo.update_all(set: [is_primary: false])
  end

  def update_contact(%EmergencyContact{} = contact, attrs) do
    attrs = Map.drop(attrs, ["phone", :phone])

    with {:ok, trust} <- trust_changes(contact, attrs) do
      Repo.transaction(fn ->
        case contact
             |> EmergencyContact.changeset(attrs)
             |> Ecto.Changeset.change(trust)
             |> Repo.update() do
          {:ok, c} ->
            if c.is_primary, do: unset_other_primary(c)
            trust_changed(contact, c)
            Repo.preload(c, :contact_user, force: true)

          {:error, cs} ->
            Repo.rollback(cs)
        end
      end)
      |> tap(fn
        {:ok, c} when trust != %{} -> reload(c.contact_user_id)
        _ -> :ok
      end)
    end
  end

  # An open app reloads its contacts, requests and family (`care_update`, api.md §9.5).
  defp reload(nil), do: :ok
  defp reload(user_id), do: Notifications.broadcast(user_id, "care_update", %{})

  # §8.1: only for a contact on the app who accepted. Sharing the last location needs
  # can_raise_sos; turning can_raise_sos off turns sharing off too.
  defp trust_changes(contact, attrs) do
    raise? = Map.get(attrs, "can_raise_sos", contact.can_raise_sos)
    share? = Map.get(attrs, "share_last_location", contact.share_last_location)
    touched? = Map.has_key?(attrs, "can_raise_sos") or Map.has_key?(attrs, "share_last_location")

    cond do
      not touched? ->
        {:ok, %{}}

      not is_boolean(raise?) or not is_boolean(share?) ->
        {:error, {:validation, %{can_raise_sos: ["must be true or false"]}}}

      (raise? or share?) and (is_nil(contact.contact_user_id) or contact.status != "accepted") ->
        {:error,
         {:unprocessable, "contact_not_accepted",
          "Only a contact who is on the app and accepted can be trusted."}}

      true ->
        {:ok, %{can_raise_sos: raise?, share_last_location: raise? and share?}}
    end
  end

  defp trust_changed(
         %EmergencyContact{can_raise_sos: before},
         %EmergencyContact{can_raise_sos: now} = c
       )
       when before != now do
    owner = Repo.get!(User, c.user_id)
    action = if now, do: "contact.trust_granted", else: "contact.trust_revoked"

    AuditLog.record({:user, c.user_id}, action, {:emergency_contact, c.id}, %{
      contact_user_id: c.contact_user_id,
      share_last_location: c.share_last_location
    })

    {title, body} =
      if now,
        do:
          {"You are a trusted contact",
           "#{User.display_name(owner)} made you a trusted contact. You can raise an SOS for them."},
        else:
          {"Trusted contact removed",
           "#{User.display_name(owner)} no longer lets you raise an SOS for them."}

    data = %{type: "trust_changed", route: "/me/trusted-by"}
    Notifications.push(c.contact_user_id, title, body, data)
  end

  defp trust_changed(%EmergencyContact{share_last_location: before}, %EmergencyContact{} = c)
       when before != c.share_last_location do
    AuditLog.record({:user, c.user_id}, "contact.trust_updated", {:emergency_contact, c.id}, %{
      share_last_location: c.share_last_location
    })
  end

  defp trust_changed(_before, _after), do: :ok

  @doc """
  People who let `me` raise an SOS for them (§8.1): `[%{contact, user, home_place_name,
  has_last_location, last_location_age_s, open_sos_event_id}]`. The location fields are only set when they share
  it with me and it is under 24 h old (the rule `last_known` uses).
  """
  def trusted_by(%User{id: me}) do
    rows =
      Repo.all(
        from c in EmergencyContact,
          join: u in User,
          on: u.id == c.user_id,
          where:
            c.contact_user_id == ^me and c.status == "accepted" and c.can_raise_sos and
              u.status == "active",
          order_by: [asc: u.name, asc: c.id],
          select: {c, u}
      )

    ids = Enum.map(rows, fn {_c, u} -> u.id end)

    homes =
      from(p in Place,
        where: p.user_id in ^ids,
        distinct: p.user_id,
        order_by: [p.user_id, p.id],
        select: {p.user_id, p.name}
      )
      |> Repo.all()
      |> Map.new()

    open_sos =
      from(e in SosBharat.Safety.SosEvent,
        where: e.user_id in ^ids and e.status in ["countdown", "active"],
        order_by: e.id,
        select: {e.user_id, e.id}
      )
      |> Repo.all()
      |> Map.new()

    now = SosBharat.Clock.now()

    Enum.map(rows, fn {c, u} ->
      age =
        if c.share_last_location and u.last_location != nil and u.last_location_at != nil,
          do: DateTime.diff(now, u.last_location_at)

      age = if age && age < 86_400, do: max(age, 0)

      %{
        contact: c,
        user: u,
        home_place_name: homes[u.id],
        has_last_location: age != nil,
        last_location_age_s: age,
        open_sos_event_id: open_sos[u.id]
      }
    end)
  end

  def delete_contact(%EmergencyContact{} = c) do
    with {:ok, c} <- Repo.delete(c) do
      reload(c.contact_user_id)
      {:ok, c}
    end
  end

  @doc "People who listed me as their emergency contact."
  def contact_requests(%User{id: id}) do
    Repo.all(
      from c in EmergencyContact,
        where: c.contact_user_id == ^id,
        order_by: [desc: c.id],
        preload: [:user]
    )
  end

  def respond_contact_request(%User{id: uid}, id, decision)
      when decision in ["accepted", "declined"] do
    case Repo.get(EmergencyContact, id) do
      %EmergencyContact{contact_user_id: ^uid} = c ->
        with {:ok, c} <- c |> Ecto.Changeset.change(status: decision) |> Repo.update() do
          reload(c.user_id)
          {:ok, c}
        end

      _ ->
        {:error, :not_found}
    end
  end

  # ------------------------------------------------------------------ places

  def list_places(%User{id: id}, kind \\ "volunteer") do
    Repo.all(from p in Place, where: p.user_id == ^id and p.kind == ^kind, order_by: p.id)
  end

  def get_place(%User{id: uid}, id) do
    case Repo.get(Place, id) do
      %Place{user_id: ^uid, kind: "volunteer"} = p -> {:ok, p}
      _ -> {:error, :not_found}
    end
  end

  @doc """
  SQL used by the local-commerce migration (and its test): each business place of a volunteer
  also becomes a volunteer place named "<shop> (shop)" when the place rules allow it (fewer than
  #{@max_places} volunteer places, none within #{@min_place_distance_m} m).
  """
  def business_places_to_volunteer_sql do
    """
    DO $$
    DECLARE r record;
    BEGIN
      FOR r IN
        SELECT b.id, b.user_id, b.geo, left(coalesce(s.name, b.name), 93) || ' (shop)' AS new_name
        FROM places b
        JOIN users u ON u.id = b.user_id AND u.is_volunteer
        LEFT JOIN shops s ON s.user_id = b.user_id
        WHERE b.kind = 'business'
        ORDER BY b.id
      LOOP
        IF (SELECT count(*) FROM places WHERE user_id = r.user_id AND kind = 'volunteer') < 3
           AND NOT EXISTS (SELECT 1 FROM places WHERE user_id = r.user_id AND kind = 'volunteer'
                           AND ST_DWithin(geo, r.geo, 500)) THEN
          UPDATE places SET kind = 'volunteer', name = r.new_name WHERE id = r.id;
        END IF;
      END LOOP;
    END $$;
    """
  end

  @doc "Adds a volunteer place: at most 3 per user, each ≥ 500 m from the others (PostGIS)."
  def create_place(%User{} = user, params) do
    with {:ok, geo} <- parse_geo(params) do
      Repo.transaction(fn ->
        case insert_volunteer_place(user, geo, params["name"]) do
          {:ok, place} -> place
          {:error, {:rule, code}} -> Repo.rollback({:unprocessable, code, rule_text(code)})
          {:error, cs} -> Repo.rollback(cs)
        end
      end)
      |> tap(&award_place(user, &1))
    end
  end

  @doc """
  Inserts a volunteer place inside the caller's transaction, following the place rules
  (only volunteer places count; shops never do). Never rolls back: returns `{:ok, place}`,
  `{:error, {:rule, "place_limit" | "place_too_close"}}` or `{:error, changeset}`.
  Award points with `award_place/2` after the transaction commits.
  """
  def insert_volunteer_place(%User{} = user, %Elixir.Geo.Point{} = geo, name) do
    lock_user(user.id, "places")

    count =
      Repo.aggregate(
        from(p in Place, where: p.user_id == ^user.id and p.kind == "volunteer"),
        :count
      )

    cond do
      count >= @max_places ->
        {:error, {:rule, "place_limit"}}

      too_close?(user.id, geo, nil) ->
        {:error, {:rule, "place_too_close"}}

      true ->
        %Place{user_id: user.id, kind: "volunteer"}
        |> Place.changeset(%{name: name, geo: geo})
        |> Repo.insert()
    end
  end

  @doc false
  def award_place(%User{} = user, {:ok, %Place{} = place}),
    do: Rewards.award(user.id, "register_volunteer", {"place", place.id})

  def award_place(_user, _), do: :ok

  defp rule_text("place_limit"), do: "At most #{@max_places} volunteer places."

  defp rule_text("place_too_close"),
    do: "A volunteer place must be at least #{@min_place_distance_m} m from your other places."

  @doc "The user's home neighbourhood cell: the cell of their first volunteer place."
  def home_cell(user_id) do
    Repo.one(
      from p in Place,
        where: p.user_id == ^user_id and p.kind == "volunteer",
        order_by: [asc: p.id],
        limit: 1,
        select: p.cell
    )
  end

  def update_place(%Place{} = place, params) do
    geo =
      case Geo.parse(params) do
        {:ok, g} -> {:ok, g}
        :none -> {:ok, nil}
        :error -> {:error, {:validation, %{lat: ["lat/lng are invalid"]}}}
      end

    with {:ok, geo} <- geo do
      Repo.transaction(fn ->
        lock_user(place.user_id, "places")

        if geo && too_close?(place.user_id, geo, place.id) do
          Repo.rollback(
            {:unprocessable, "place_too_close",
             "A volunteer place must be at least #{@min_place_distance_m} m from your other places."}
          )
        end

        attrs = %{"name" => params["name"] || place.name}
        attrs = if geo, do: Map.put(attrs, "geo", geo), else: attrs

        case place |> Place.changeset(attrs) |> Repo.update() do
          {:ok, p} -> p
          {:error, cs} -> Repo.rollback(cs)
        end
      end)
    end
  end

  def delete_place(%Place{} = p), do: Repo.delete(p)

  defp parse_geo(params) do
    case Geo.parse(params) do
      {:ok, g} -> {:ok, g}
      _ -> {:error, {:validation, %{lat: ["lat and lng are required and must be valid"]}}}
    end
  end

  defp too_close?(user_id, %Elixir.Geo.Point{coordinates: {lng, lat}}, except_id) do
    q =
      from p in Place,
        where:
          p.user_id == ^user_id and p.kind == "volunteer" and
            fragment(
              "ST_DWithin(?, ST_SetSRID(ST_MakePoint(?, ?), 4326)::geography, ?)",
              p.geo,
              ^lng,
              ^lat,
              ^(@min_place_distance_m * 1.0)
            )

    q = if except_id, do: where(q, [p], p.id != ^except_id), else: q
    Repo.exists?(q)
  end

  @doc false
  def lock_user(user_id, scope) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1), $2::int)", [scope, user_id])
  end

  # ------------------------------------------------------------------ radar

  @doc """
  Anonymised volunteers around a point: bearing and distance (rounded to 10 m) of each
  volunteer's nearest place, with profession and points. Never ids or coordinates.
  """
  # sobelow_skip ["SQL.Query"]
  def volunteers_nearby(%User{id: me}, params) do
    radius =
      case Integer.parse(to_string(params["radius_m"] || "1000")) do
        {r, ""} -> r
        _ -> -1
      end

    with {:ok, %Elixir.Geo.Point{coordinates: {lng, lat}}} <- parse_geo(params),
         :ok <-
           if(radius in 100..5000,
             do: :ok,
             else: {:error, {:validation, %{radius_m: ["must be between 100 and 5000"]}}}
           ) do
      sql = """
      SELECT bearing, distance, profession, points FROM (
        SELECT DISTINCT ON (u.id)
          degrees(ST_Azimuth(ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, p.geo)) AS bearing,
          ST_Distance(p.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography) AS distance,
          u.profession, u.points
        FROM places p JOIN users u ON u.id = p.user_id
        WHERE p.kind = 'volunteer' AND u.is_volunteer AND u.status = 'active' AND u.id <> $4
          AND ST_DWithin(p.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, $3)
        ORDER BY u.id, distance
      ) v ORDER BY distance LIMIT 200
      """

      %{rows: rows} = Repo.query!(sql, [lng, lat, radius * 1.0, me])

      {:ok,
       Enum.map(rows, fn [bearing, distance, profession, points] ->
         %{
           bearing_deg: if(bearing, do: Float.round(bearing * 1.0, 0), else: 0.0),
           distance_m: round(distance / 10) * 10,
           profession: profession,
           points: points
         }
       end)}
    end
  end

  # ------------------------------------------------------------------ trust stats

  def trust_stats do
    Cache.fetch(:trust_stats, :timer.minutes(5), fn ->
      users = Repo.aggregate(from(u in User, where: u.status == "active"), :count)

      volunteers =
        Repo.one(
          from u in User,
            join: p in Place,
            on: p.user_id == u.id and p.kind == "volunteer",
            where: u.is_volunteer and u.status == "active",
            select: count(u.id, :distinct)
        )

      places = Repo.aggregate(from(p in Place, where: p.kind == "volunteer"), :count)
      resolved = Repo.aggregate(from(e in SosEvent, where: e.status == "resolved"), :count)
      helpers = Repo.one(from r in Responder, select: count(r.user_id, :distinct))

      %{
        users: users,
        volunteers: volunteers,
        places: places,
        sos_resolved: resolved,
        responders: helpers
      }
    end)
  end
end
