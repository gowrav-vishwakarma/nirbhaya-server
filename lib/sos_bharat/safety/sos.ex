defmodule SosBharat.Safety.Sos do
  @moduledoc """
  The SOS lifecycle (docs/api.md §2.6). The server owns every timer:

  1. `create/3` → status `countdown` (or `active` when `countdown_s` is 0) and a
     `SosAlertContacts` job at `alert_at`.
  2. `alert_contacts/1` → `active`, alerts contacts (level 1), schedules `SosEscalate`.
  3. `auto_escalate/2` → nearby volunteers (level 2), then 3× radius (level 3) if nobody accepted.
  4. `cancel/2`, `resolve/2` close the LiveKit room; events open for 24 h are auto-resolved.

  Authorisation is checked by callers through `SosBharat.Policy`.
  """
  import Ecto.Query
  require Logger

  alias SosBharat.{AuditLog, Clock, Notifications, Policy, Repo, Rewards, Settings}
  alias SosBharat.Accounts.{Accessory, User}
  alias SosBharat.Media.LiveKit

  alias SosBharat.Safety.{
    EmergencyContact,
    Responder,
    SosAlert,
    SosEvent,
    SosFeedback,
    SosLocation
  }

  alias SosBharat.Safety.Workers.{SosAlertContacts, SosCloseRoom, SosEscalate, SosStartRecording}

  @open ["countdown", "active"]
  @location_throttle_ms 3_000
  @auto_resolve_after_s 24 * 3600
  @max_volunteers_per_level 200

  # ------------------------------------------------------------------ reads

  def get(id) do
    case Integer.parse(to_string(id)) do
      {id, ""} -> Repo.get(SosEvent, id)
      _ -> nil
    end
  end

  def current(%User{id: uid}) do
    Repo.one(
      from e in SosEvent,
        where: e.user_id == ^uid and e.status in @open,
        order_by: [desc: e.id],
        limit: 1
    )
  end

  @doc "Detail view data: event, owner, responders (with distance from the event)."
  def details(%SosEvent{} = e) do
    responders =
      from(r in Responder,
        join: u in assoc(r, :user),
        where: r.sos_event_id == ^e.id,
        order_by: r.accepted_at,
        select: %{
          id: r.id,
          user_id: u.id,
          name: u.name,
          sos_id: u.sos_id,
          avatar_key: u.avatar_key,
          show_full_name: u.show_full_name,
          is_ambassador: u.is_ambassador,
          status: r.status,
          eta_s: r.eta_s,
          geo: r.geo,
          distance_m:
            fragment(
              "CASE WHEN ? IS NULL OR ?::geography IS NULL THEN NULL ELSE ST_Distance(?, ?::geography) END",
              r.geo,
              ^e.geo,
              r.geo,
              ^e.geo
            )
        }
      )
      |> Repo.all()

    %{event: e, owner: Repo.get(User, e.user_id), responders: responders, raised_by: raiser(e)}
  end

  @doc "`%{user, relationship}` of whoever raised the event for its owner (§8), or nil."
  def raiser(%SosEvent{raised_by_id: nil}), do: nil

  def raiser(%SosEvent{raised_by_id: rid, user_id: owner_id}) do
    case Repo.get(User, rid) do
      nil ->
        nil

      user ->
        relationship =
          Repo.one(
            from c in EmergencyContact,
              where: c.user_id == ^owner_id and c.contact_user_id == ^rid,
              select: c.relationship,
              limit: 1
          )

        %{user: user, relationship: relationship}
    end
  end

  @doc """
  How `user` relates to the event, for what they may see (§6.3): `:owner`, `:contact` (an
  emergency contact of the owner who hasn't declined) or `:volunteer`.
  """
  def viewer_role(%SosEvent{user_id: uid}, %User{id: uid}), do: :owner
  def viewer_role(%SosEvent{raised_by_id: uid}, %User{id: uid}) when not is_nil(uid), do: :raiser

  def viewer_role(%SosEvent{user_id: owner_id}, %User{id: uid}) do
    contact? =
      Repo.exists?(
        from c in SosBharat.Safety.EmergencyContact,
          where: c.user_id == ^owner_id and c.contact_user_id == ^uid and c.status != "declined"
      )

    if contact?, do: :contact, else: :volunteer
  end

  def history(%User{id: uid}, params) do
    SosBharat.Pagination.by_id_desc(
      from(e in SosEvent, where: e.user_id == ^uid, preload: :raised_by),
      params
    )
  end

  # ------------------------------------------------------------------ create

  @doc "Raises an SOS. Retrying with the same idempotency key returns the same event."
  def create(%User{} = user, params, idempotency_key) do
    case Repo.get_by(SosEvent, user_id: user.id, idempotency_key: idempotency_key) do
      %SosEvent{} = e ->
        {:ok, e, :replayed}

      nil ->
        with {:ok, countdown} <- countdown(params),
             {:ok, geo} <- optional_geo(params),
             {:ok, device_id} <- trigger_device(user, params["trigger_device_id"]) do
          do_create(user, params, idempotency_key, countdown, geo, device_id, %{})
        end
    end
  end

  defp countdown(params) do
    case params["countdown_s"] do
      nil -> {:ok, Settings.sos(:cancel_seconds)}
      n when is_integer(n) and n >= 0 and n <= 60 -> {:ok, n}
      _ -> {:error, {:validation, %{countdown_s: ["must be an integer between 0 and 60"]}}}
    end
  end

  defp optional_geo(params) do
    case SosBharat.Geo.parse(params) do
      {:ok, g} -> {:ok, g}
      :none -> {:ok, nil}
      :error -> {:error, {:validation, %{lat: ["lat/lng are invalid"]}}}
    end
  end

  defp trigger_device(_user, nil), do: {:ok, nil}

  defp trigger_device(%User{id: uid}, id) when is_integer(id) do
    case Repo.get(Accessory, id) do
      %Accessory{user_id: ^uid, id: id} -> {:ok, id}
      _ -> {:error, {:validation, %{trigger_device_id: ["is not one of your accessories"]}}}
    end
  end

  defp trigger_device(_user, _),
    do: {:error, {:validation, %{trigger_device_id: ["is invalid"]}}}

  # `remote` (§8): %{raised_by: user, location_source, contacts_only}. A remote SOS is the same
  # event with `raised_by_id` and no countdown; it never supersedes an open SOS (returns it).
  defp do_create(user, params, key, countdown, geo, device_id, remote) do
    now = Clock.now()
    alert_at = DateTime.add(now, countdown)

    cs =
      %SosEvent{
        user_id: user.id,
        status: if(countdown == 0, do: "active", else: "countdown"),
        alert_at: alert_at,
        idempotency_key: key,
        trigger_device_id: device_id,
        geo: geo,
        last_location_at: geo && now,
        silent: user.sos_silent_default
      }
      |> SosEvent.create_changeset(params)
      |> remote_changes(remote)

    Repo.transaction(fn ->
      SosBharat.Safety.lock_user(user.id, "sos")

      # A retry that raced us past the first lookup.
      if existing = Repo.get_by(SosEvent, user_id: user.id, idempotency_key: key) do
        Repo.rollback({:replayed, existing})
      end

      open = Repo.all(from e in SosEvent, where: e.user_id == ^user.id and e.status in @open)

      case {remote, open} do
        {%{raised_by: _}, [current | _]} -> Repo.rollback({:existing, current})
        _ -> Enum.each(open, &do_cancel(&1, :superseded))
      end

      event =
        case Repo.insert(cs) do
          {:ok, e} -> e
          {:error, cs} -> Repo.rollback(cs)
        end

      event =
        event |> Ecto.Changeset.change(media_room: LiveKit.sos_room(event.id)) |> Repo.update!()

      if geo do
        Repo.insert!(%SosLocation{
          sos_event_id: event.id,
          geo: geo,
          accuracy_m: event.accuracy_m,
          recorded_at: now
        })
      end

      {:ok, _} =
        Oban.insert(SosAlertContacts.new(%{"sos_event_id" => event.id}, scheduled_at: alert_at))

      SosBharatWeb.Endpoint.broadcast("admin:sos", "event_created", %{
        sos_event_id: event.id,
        user_id: user.id,
        status: event.status
      })

      audit_created(event, user, remote)
      event
    end)
    |> created_result(user, remote)
  end

  defp audit_created(event, user, %{raised_by: raiser}) do
    AuditLog.record({:user, raiser.id}, "sos.raised_for", {:sos_event, event.id}, %{
      for_user_id: user.id,
      location_source: event.location_source,
      notify_nearby_now: not event.contacts_only
    })
  end

  defp audit_created(event, user, _remote) do
    AuditLog.record({:user, user.id}, "sos.created", {:sos_event, event.id}, %{
      trigger_source: event.trigger_source
    })
  end

  defp created_result({:ok, event}, user, remote) do
    if remote[:raised_by], do: notify_raised_for(event, user, remote.raised_by)
    {:ok, event, :created}
  end

  defp created_result({:error, {:replayed, e}}, _user, _remote), do: {:ok, e, :replayed}
  defp created_result({:error, {:existing, e}}, _user, _remote), do: {:ok, e, :existing}
  defp created_result({:error, reason}, _user, _remote), do: {:error, reason}

  defp remote_changes(cs, %{raised_by: raiser} = remote) do
    cs
    |> Ecto.Changeset.put_change(:raised_by_id, raiser.id)
    |> Ecto.Changeset.put_change(:location_source, remote.location_source)
    |> Ecto.Changeset.put_change(:contacts_only, remote.contacts_only)
    |> Ecto.Changeset.put_change(:trigger_source, "other")
    |> Ecto.Changeset.validate_length(:note, max: 500)
  end

  defp remote_changes(cs, _), do: cs

  # ------------------------------------------------------------------ remote (§8)

  @remote_per_person 3
  @remote_per_day 10

  @doc """
  A trusted contact raises an SOS for `for_user_id` (§8.3). The caller must be an accepted
  contact with `can_raise_sos`, else `{:error, :not_found}`. Returns `{:ok, event, mode}` with
  mode `:created`, `:replayed` (same Idempotency-Key) or `:existing` (an SOS is already open).
  """
  def create_for(%User{} = raiser, params, key) do
    with {:ok, person, contact} <- trusted(raiser, params["for_user_id"]) do
      case Repo.get_by(SosEvent,
             user_id: person.id,
             idempotency_key: key,
             raised_by_id: raiser.id
           ) do
        %SosEvent{} = e ->
          {:ok, e, :replayed}

        nil ->
          case current(person) do
            %SosEvent{} = e -> {:ok, e, :existing}
            nil -> create_remote(raiser, person, contact, params, key)
          end
      end
    end
  end

  defp create_remote(raiser, person, contact, params, key) do
    with :ok <- remote_limits(raiser, person),
         {:ok, source, geo} <- remote_location(person, contact, params),
         {:ok, notify_now} <- bool(params["notify_nearby_now"], true) do
      params = Map.take(params, ["threat", "note"])

      do_create(person, params, key, 0, geo, nil, %{
        raised_by: raiser,
        location_source: source,
        contacts_only: not notify_now
      })
    end
  end

  defp trusted(%User{id: rid}, for_user_id) do
    with {id, ""} <- Integer.parse(to_string(for_user_id)),
         %EmergencyContact{} = c <-
           Repo.one(
             from c in EmergencyContact,
               join: u in User,
               on: u.id == c.user_id,
               where:
                 c.user_id == ^id and c.contact_user_id == ^rid and c.status == "accepted" and
                   c.can_raise_sos and u.status == "active",
               limit: 1
           ) do
      {:ok, Repo.get!(User, id), c}
    else
      _ -> {:error, :not_found}
    end
  end

  defp remote_limits(raiser, person) do
    since = DateTime.add(Clock.now(), -86_400)

    counts =
      Repo.one(
        from e in SosEvent,
          where: e.raised_by_id == ^raiser.id and e.inserted_at > ^since,
          select: %{
            all: count(e.id),
            person: fragment("count(*) FILTER (WHERE ? = ?)", e.user_id, ^person.id)
          }
      )

    cond do
      not SosBharat.RateLimit.enabled?() ->
        :ok

      counts.person >= @remote_per_person ->
        {:error,
         {:limit, "remote_sos_limit",
          "You can raise at most #{@remote_per_person} SOS for the same person in 24 hours."}}

      counts.all >= @remote_per_day ->
        {:error,
         {:limit, "remote_sos_limit", "You can raise at most #{@remote_per_day} SOS a day."}}

      true ->
        :ok
    end
  end

  defp remote_location(person, contact, params) do
    case params["location_source"] do
      "home_place" ->
        home_place(person, params["place_id"])

      "last_known" ->
        last_known(person, contact)

      "map_pick" ->
        map_pick(params)

      _ ->
        {:error,
         {:validation, %{location_source: ["must be home_place, last_known or map_pick"]}}}
    end
  end

  defp home_place(person, place_id) do
    q = from p in SosBharat.Safety.Place, where: p.user_id == ^person.id, order_by: p.id
    q = if place_id, do: from(p in q, where: p.id == ^(int(place_id) || 0)), else: q

    case Repo.one(from p in q, limit: 1) do
      nil -> {:error, {:validation, %{place_id: ["is not one of their places"]}}}
      place -> {:ok, "home_place", place.geo}
    end
  end

  defp last_known(person, contact) do
    fresh? =
      not is_nil(person.last_location) and not is_nil(person.last_location_at) and
        DateTime.diff(Clock.now(), person.last_location_at) < 86_400

    if contact.share_last_location and fresh?,
      do: {:ok, "last_known", person.last_location},
      else:
        {:error,
         {:unprocessable, "last_location_unavailable",
          "Their last known location is not shared with you or is older than 24 hours."}}
  end

  defp map_pick(params) do
    case SosBharat.Geo.parse(params) do
      {:ok, geo} -> {:ok, "map_pick", geo}
      _ -> {:error, {:validation, %{lat: ["lat and lng are required for map_pick"]}}}
    end
  end

  defp bool(nil, default), do: {:ok, default}
  defp bool(b, _) when is_boolean(b), do: {:ok, b}
  defp bool(_, _), do: {:error, {:validation, %{notify_nearby_now: ["must be true or false"]}}}

  defp int(n) when is_integer(n), do: n

  defp int(s) do
    case Integer.parse(to_string(s)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  # High-priority push to the person: "Rohit raised an SOS for you. Tap I'm OK if you're fine."
  defp notify_raised_for(event, person, raiser) do
    data = %{
      type: "sos_raised_for_you",
      sos_event_id: event.id,
      route: "/sos-events/#{event.id}/owner-check"
    }

    title = "SOS raised for you"
    body = "#{User.first_name(raiser)} raised an SOS for you. Tap I'm OK if you're fine."

    Notifications.broadcast(
      person.id,
      "sos_raised_for_you",
      Map.merge(data, %{title: title, body: body})
    )

    Notifications.push(person.id, title, body, data, sos: :quiet)
  end

  @doc "The person says they are fine: cancels with reason `owner_ok` and tells everyone (§8.3)."
  def owner_ok(%SosEvent{} = e) do
    with :ok <- ensure_open(e) do
      Repo.transaction(fn ->
        AuditLog.record({:user, e.user_id}, "sos.owner_ok", {:sos_event, e.id})
        do_cancel(e, :owner_ok, e.user_id)
      end)
    end
  end

  @doc "The person needs help: noted, the raiser is told, and the owner gets the media payload."
  def owner_needs_help(%SosEvent{} = e, %User{} = owner) do
    with :ok <- ensure_open(e) do
      e = append_note(e, owner, "I need help")
      broadcast(e, "owner_responded", %{response: "need_help"})

      if e.raised_by_id do
        Notifications.push(
          e.raised_by_id,
          "#{User.first_name(owner)} needs help",
          "#{User.first_name(owner)} confirmed they need help (SOS ##{e.id}).",
          %{type: "sos_update", sos_event_id: e.id, route: "/sos-events/#{e.id}"},
          sos: helper_sound(e.raised_by_id)
        )
      end

      {:ok, e, media_for_owner(e, owner)}
    end
  end

  @doc "Appends `{by, name, text, at}` to the event's notes (owner or raiser)."
  def add_note(%SosEvent{} = e, %User{} = user, text) do
    cond do
      not is_binary(text) or String.trim(text) == "" ->
        {:error, {:validation, %{note: ["can't be blank"]}}}

      String.length(text) > 500 ->
        {:error, {:validation, %{note: ["should be at most 500 character(s)"]}}}

      true ->
        with :ok <- ensure_open(e) do
          e = append_note(e, user, String.trim(text))
          broadcast_status(e)
          {:ok, e}
        end
    end
  end

  defp append_note(e, user, text) do
    entry = %{
      "by" => user.id,
      "name" => User.first_name(user),
      "text" => text,
      "at" => DateTime.to_iso8601(Clock.now())
    }

    now = Clock.now()

    {1, [e]} =
      from(ev in SosEvent,
        where: ev.id == ^e.id,
        select: ev,
        update: [
          set: [
            notes: fragment("? || jsonb_build_array(?::jsonb)", ev.notes, ^entry),
            updated_at: ^now
          ]
        ]
      )
      |> Repo.update_all([])

    e
  end

  # ------------------------------------------------------------------ media

  def media_for_owner(%SosEvent{} = e, %User{} = owner) do
    token = LiveKit.participant_token(e.media_room, "user-#{owner.id}", owner.name, :publisher)
    LiveKit.media_payload(e.media_room, token)
  end

  @doc "LiveKit token: the owner publishes; accepted responders and contacts view (and may talk)."
  def media_token(%SosEvent{} = e, %User{} = user) do
    role =
      if Policy.authorize(:sos_publish, user, e) == :ok,
        do: {:ok, :publisher},
        else: with(:ok <- Policy.authorize(:sos_view_media, user, e), do: {:ok, :viewer})

    with {:ok, role} <- role, :ok <- ensure_open(e) do
      case role do
        :publisher ->
          {:ok, media_for_owner(e, user)}

        :viewer ->
          token = LiveKit.participant_token(e.media_room, "user-#{user.id}", user.name, :viewer)
          {:ok, LiveKit.media_payload(e.media_room, token)}
      end
    end
  end

  defp closed, do: {:error, {:conflict, "sos_closed", "This SOS is no longer active."}}

  # ------------------------------------------------------------------ step 2: contacts

  @doc "Runs at `alert_at`: activates the event and alerts contacts (level 1)."
  def alert_contacts(event_id) do
    now = Clock.now()

    result =
      Repo.transaction(fn ->
        event = Repo.one(from e in SosEvent, where: e.id == ^event_id, lock: "FOR UPDATE")

        if is_nil(event) or not SosEvent.open?(event) or event.escalation_level >= 1 do
          Repo.rollback(:noop)
        end

        owner = Repo.get!(User, event.user_id)

        recipients =
          from(c in EmergencyContact,
            join: u in User,
            on: u.id == c.contact_user_id,
            where:
              c.user_id == ^owner.id and c.status in ["pending", "accepted"] and
                u.status != "blocked" and u.id != ^(event.raised_by_id || 0),
            distinct: true,
            select: c.contact_user_id
          )
          |> Repo.all()

        rows =
          Enum.map(recipients, fn rid ->
            %{
              sos_event_id: event.id,
              recipient_id: rid,
              kind: "contact",
              status: "sent",
              place_name: owner.name,
              inserted_at: now,
              updated_at: now
            }
          end)

        {n, inserted} =
          Repo.insert_all(SosAlert, rows, on_conflict: :nothing, returning: [:id, :recipient_id])

        event =
          event
          |> Ecto.Changeset.change(
            status: "active",
            escalation_level: 1,
            informed_count: event.informed_count + n,
            escalate_at: DateTime.add(now, Settings.sos(:volunteer_delay_seconds))
          )
          |> Repo.update!()

        AuditLog.record(:system, "sos.level1_contacts", {:sos_event, event.id}, %{informed: n})
        {event, owner, inserted}
      end)

    case result do
      {:ok, {event, owner, inserted}} ->
        remote = raiser(event)
        Enum.each(inserted, &notify_alert(event, owner, &1, :contact, remote))
        broadcast_status(event)

        if owner.sos_record and LiveKit.config()[:egress_enabled] do
          Oban.insert(SosStartRecording.new(%{"sos_event_id" => event.id}))
        end

        next_level =
          if event.contacts_only do
            2
          else
            alert_volunteers(event, 2)
            3
          end

        Oban.insert(
          SosEscalate.new(%{"sos_event_id" => event.id, "level" => next_level},
            scheduled_at: event.escalate_at
          )
        )

        {:ok, event}

      {:error, :noop} ->
        :noop
    end
  end

  defp notify_alert(
         %SosEvent{} = e,
         %User{} = owner,
         %{id: alert_id, recipient_id: rid},
         kind,
         remote
       ) do
    {title, body} = alert_text(e, owner, kind, remote)

    data = %{
      type: "sos_alert",
      sos_event_id: e.id,
      alert_id: alert_id,
      route: "/sos-alerts/#{alert_id}"
    }

    Notifications.broadcast(rid, "sos_alert", Map.merge(data, %{title: title, body: body}))
    Notifications.push(rid, title, body, data, sos: helper_sound(rid))
  end

  # A helper can be in danger too: no siren while their own SOS is open.
  defp helper_sound(user_id), do: if(current(%User{id: user_id}), do: :quiet, else: :siren)

  defp alert_text(e, owner, :contact, nil) do
    pending = if is_nil(e.geo), do: " (location pending)", else: ""

    {if(e.contacts_only, do: "Help Needed ##{e.id}", else: "Emergency Alert ##{e.id}"),
     "#{owner.name || "Someone"} needs help!#{pending}"}
  end

  # §8.3: "SOS for Kamla D., raised by Rohit D. (son): Seen on CCTV… They may not be able to answer."
  defp alert_text(e, owner, :contact, %{user: raiser, relationship: rel}) do
    rel = if rel in [nil, ""], do: "", else: " (#{rel})"
    note = if e.note in [nil, ""], do: "", else: ": #{e.note}"

    {"SOS for #{User.display_name(owner)} ##{e.id}",
     "SOS for #{User.display_name(owner)}, raised by #{User.display_name(raiser)}#{rel}#{note}. " <>
       "They may not be able to answer."}
  end

  defp alert_text(e, _owner, {:volunteer, distance, place}, remote) do
    extra = if remote, do: " Raised by a family member; they may not be able to answer.", else: ""

    {"SOS Alert ##{e.id}",
     "Someone nearby needs help! #{round(distance)} meters away from your #{place}.#{extra}"}
  end

  # ------------------------------------------------------------------ step 3: volunteers

  @doc """
  Escalation job body. `level` 2 = nearby radius, 3 = 3× radius. Skips when someone already
  accepted, the owner turned auto-notify off, or the event is closed. Without a location fix it
  asks to be retried (`{:snooze, s}`) for up to an hour.
  """
  def auto_escalate(event_id, level) do
    event = Repo.get(SosEvent, event_id)

    cond do
      is_nil(event) or event.status != "active" -> :ok
      event.accepted_count > 0 or event.escalation_level >= level -> :ok
      not Repo.get!(User, event.user_id).auto_notify_nearby -> :ok
      is_nil(event.geo) and DateTime.diff(Clock.now(), event.inserted_at) > 3600 -> :ok
      is_nil(event.geo) -> {:snooze, 20}
      true -> do_escalate_job(event, level)
    end
  end

  defp do_escalate_job(event, level) do
    {:ok, _n} = alert_volunteers(event, level)

    if level == 2 do
      at = DateTime.add(Clock.now(), Settings.sos(:volunteer_delay_seconds))
      Oban.insert(SosEscalate.new(%{"sos_event_id" => event.id, "level" => 3}, scheduled_at: at))
    end

    :ok
  end

  @doc "Owner or an alerted contact asks to notify nearby volunteers now (policy checked by caller)."
  def escalate_now(%SosEvent{} = event, %User{} = user) do
    cond do
      not SosEvent.open?(event) ->
        closed()

      is_nil(event.geo) ->
        {:error, {:unprocessable, "location_pending", "Waiting for the first location fix."}}

      true ->
        if event.status == "countdown", do: alert_contacts(event.id)
        event = Repo.get!(SosEvent, event.id)
        event = event |> Ecto.Changeset.change(contacts_only: false) |> Repo.update!()
        level = if event.escalation_level < 2, do: 2, else: 3
        {:ok, n} = alert_volunteers(event, level)

        AuditLog.record({:user, user.id}, "sos.escalated_manually", {:sos_event, event.id}, %{
          level: level
        })

        {:ok, %{notified: n, level: level, event: Repo.get!(SosEvent, event.id)}}
    end
  end

  # Nearest volunteers first: GiST on places.geo for the radius, one row per user (their
  # nearest place), then the closest N.
  @volunteer_sql """
  SELECT id, name, distance FROM (
    SELECT DISTINCT ON (p.user_id) p.user_id AS id, p.name,
      ST_Distance(p.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography) AS distance
    FROM places p JOIN users u ON u.id = p.user_id
    WHERE p.kind = 'volunteer' AND u.is_volunteer AND u.status = 'active' AND u.id <> $4
      AND ST_DWithin(p.geo, ST_SetSRID(ST_MakePoint($1, $2), 4326)::geography, $3)
      AND NOT EXISTS (SELECT 1 FROM emergency_contacts c
                      WHERE c.user_id = $4 AND c.contact_user_id = u.id)
      AND NOT EXISTS (SELECT 1 FROM sos_alerts a WHERE a.sos_event_id = $5 AND a.recipient_id = u.id)
    ORDER BY p.user_id, distance
  ) v
  ORDER BY distance, id
  LIMIT $6
  """

  @doc false
  def volunteer_sql, do: @volunteer_sql

  @doc "Alerts volunteers with a volunteer place near the event. Returns `{:ok, count}`."
  def alert_volunteers(%SosEvent{geo: nil}, _level), do: {:ok, 0}

  def alert_volunteers(%SosEvent{} = event, level) do
    factor = Settings.get("sos.wider_radius_factor", 3)
    factor = if is_number(factor) and factor >= 1 and factor <= 10, do: factor, else: 3
    radius = Settings.sos(:nearby_radius_m) * if(level >= 3, do: factor, else: 1)
    %Geo.Point{coordinates: {lng, lat}} = event.geo
    now = Clock.now()

    %{rows: rows} =
      Repo.query!(@volunteer_sql, [
        lng,
        lat,
        radius * 1.0,
        event.user_id,
        event.id,
        @max_volunteers_per_level
      ])

    alerts =
      Enum.map(rows, fn [uid, place, distance] ->
        %{
          sos_event_id: event.id,
          recipient_id: uid,
          kind: "volunteer",
          status: "sent",
          place_name: place,
          distance_m: distance,
          inserted_at: now,
          updated_at: now
        }
      end)

    {n, inserted} =
      Repo.insert_all(SosAlert, alerts,
        on_conflict: :nothing,
        returning: [:id, :recipient_id, :distance_m, :place_name]
      )

    {1, [event]} =
      from(e in SosEvent, where: e.id == ^event.id, select: e)
      |> Repo.update_all(
        inc: [informed_count: n],
        set: [
          escalation_level: max(event.escalation_level, level),
          contacts_only: false,
          updated_at: now
        ]
      )

    AuditLog.record(:system, "sos.level#{level}_volunteers", {:sos_event, event.id}, %{
      informed: n,
      radius_m: radius
    })

    owner = Repo.get!(User, event.user_id)
    remote = event.raised_by_id && :remote

    Enum.each(
      inserted,
      &notify_alert(event, owner, &1, {:volunteer, &1.distance_m, &1.place_name}, remote)
    )

    broadcast(event, "escalated", %{level: event.escalation_level, notified: n})
    broadcast_status(event)
    {:ok, n}
  end

  # ------------------------------------------------------------------ live location

  @doc "Stores a location of the person in danger (owner), throttled to 1 per 3 s."
  def record_location(%SosEvent{} = e, params) do
    with :ok <- ensure_open(e),
         {:ok, geo} <- required_geo(params) do
      now = Clock.now()
      recorded_at = parse_time(params["recorded_at"]) || now
      accuracy = number(params["accuracy_m"])
      cutoff = DateTime.add(now, -@location_throttle_ms, :millisecond)

      {count, _} =
        from(ev in SosEvent,
          where:
            ev.id == ^e.id and (is_nil(ev.last_location_at) or ev.last_location_at <= ^cutoff)
        )
        |> Repo.update_all(
          set: [geo: geo, accuracy_m: accuracy, last_location_at: now, updated_at: now]
        )

      if count == 1 do
        Repo.insert!(%SosLocation{
          sos_event_id: e.id,
          geo: geo,
          accuracy_m: accuracy,
          recorded_at: recorded_at
        })

        %Geo.Point{coordinates: {lng, lat}} = geo
        broadcast(e, "location", %{lat: lat, lng: lng, accuracy_m: accuracy, at: recorded_at})
        {:ok, :stored}
      else
        {:ok, :throttled}
      end
    end
  end

  defp required_geo(params) do
    case SosBharat.Geo.parse(params) do
      {:ok, g} -> {:ok, g}
      _ -> {:error, {:validation, %{lat: ["lat and lng are required and must be valid"]}}}
    end
  end

  defp number(v) do
    case SosBharat.Geo.num(v) do
      {:ok, n} when n >= 0 -> n
      _ -> nil
    end
  end

  defp parse_time(s) when is_binary(s) do
    case DateTime.from_iso8601(s) do
      {:ok, dt, _} -> if DateTime.compare(dt, Clock.now()) == :gt, do: nil, else: dt
      _ -> nil
    end
  end

  defp parse_time(_), do: nil

  defp ensure_open(e), do: if(SosEvent.open?(e), do: :ok, else: closed())

  def update(%SosEvent{} = e, attrs) do
    with :ok <- ensure_open(e),
         {:ok, e} <- e |> SosEvent.update_changeset(attrs) |> Repo.update() do
      broadcast_status(e)
      {:ok, e}
    end
  end

  # ------------------------------------------------------------------ cancel / resolve

  @doc "Cancel by the owner or (remote SOS) the raiser: `actor_id` is who cancels."
  def cancel(%SosEvent{} = e, actor_id \\ nil) do
    actor_id = actor_id || e.user_id
    reason = if actor_id == e.user_id, do: :owner, else: :raiser

    with :ok <- ensure_open(e) do
      Repo.transaction(fn -> do_cancel(e, reason, actor_id) end)
    end
  end

  defp do_cancel(%SosEvent{} = e, reason, actor_id \\ nil) do
    now = Clock.now()
    e = e |> Ecto.Changeset.change(status: "cancelled", cancelled_at: now) |> Repo.update!()
    recipients = close_alerts(e, ["sent", "seen", "accepted"])
    close_room(e)

    AuditLog.record(
      if(actor_id, do: {:user, actor_id}, else: :system),
      "sos.cancelled",
      {:sos_event, e.id},
      %{reason: reason}
    )

    {title, body} =
      case reason do
        :owner_ok ->
          name = User.first_name(Repo.get!(User, e.user_id))
          {"#{name} is OK", "#{name} says they are OK. The SOS ##{e.id} was cancelled."}

        _ ->
          {"SOS cancelled", "The SOS ##{e.id} was cancelled."}
      end

    notify_closed(e, with_coordinators(e, recipients, actor_id), title, body)
    e
  end

  # A remote SOS also tells the raiser and the person, except whoever acted.
  defp with_coordinators(%SosEvent{raised_by_id: nil}, recipients, _actor), do: recipients

  defp with_coordinators(%SosEvent{} = e, recipients, actor_id),
    do: Enum.uniq(recipients ++ [e.raised_by_id, e.user_id]) -- [actor_id]

  @doc """
  "I am safe" / resolved. `actor` is `:owner`, `:system` (24 h auto-resolve) or `{:user, id}`
  (the raiser of a remote SOS). `params` may carry `outcome` (helped|hospital|false_alarm|other)
  and `text` (§8.4).
  """
  def resolve(%SosEvent{} = e, actor \\ :owner, params \\ %{}) do
    with :ok <- ensure_open(e),
         {:ok, outcome} <- outcome(params) do
      actor_id =
        case actor do
          :owner -> e.user_id
          {:user, id} -> id
          :system -> nil
        end

      Repo.transaction(fn ->
        e =
          e
          |> Ecto.Changeset.change(
            Map.merge(%{status: "resolved", resolved_at: Clock.now()}, outcome)
          )
          |> Repo.update!()

        recipients =
          with_coordinators(
            e,
            close_alerts(e, ["sent", "seen"]) ++ accepted_recipients(e),
            actor_id
          )

        close_room(e)

        AuditLog.record(
          if(actor_id, do: {:user, actor_id}, else: :system),
          "sos.resolved",
          {:sos_event, e.id},
          Map.take(outcome, [:outcome])
        )

        owner = Repo.get!(User, e.user_id)

        notify_closed(
          e,
          recipients,
          "Safe now",
          "#{owner.name || "The person"} is safe now (SOS ##{e.id})."
        )

        e
      end)
    end
  end

  defp outcome(params) do
    outcome = params["outcome"]
    text = params["text"]

    cond do
      not is_nil(outcome) and outcome not in SosEvent.outcomes() ->
        {:error,
         {:validation, %{outcome: ["must be one of #{Enum.join(SosEvent.outcomes(), ", ")}"]}}}

      not is_nil(text) and (not is_binary(text) or String.length(text) > 500) ->
        {:error, {:validation, %{text: ["must be text of at most 500 characters"]}}}

      is_nil(outcome) ->
        {:ok, %{}}

      true ->
        {:ok, %{outcome: outcome, outcome_text: text}}
    end
  end

  defp close_alerts(e, statuses) do
    {_, rows} =
      from(a in SosAlert,
        where: a.sos_event_id == ^e.id and a.status in ^statuses,
        select: a.recipient_id
      )
      |> Repo.update_all(set: [status: "discarded", updated_at: Clock.now()])

    rows
  end

  defp accepted_recipients(e) do
    Repo.all(
      from a in SosAlert,
        where: a.sos_event_id == ^e.id and a.status == "accepted",
        select: a.recipient_id
    )
  end

  defp notify_closed(e, recipients, title, body) do
    broadcast_status(e)

    data = %{
      type: "sos_update",
      sos_event_id: e.id,
      status: e.status,
      route: "/sos-events/#{e.id}"
    }

    Enum.each(recipients, &Notifications.broadcast(&1, "alert_update", data))
    if recipients != [], do: Notifications.push(recipients, title, body, data)
  end

  defp close_room(%SosEvent{} = e) do
    if e.media_room, do: Oban.insert(SosCloseRoom.new(%{"sos_event_id" => e.id}))
  end

  @doc "Resolves events left open for 24 h (cron)."
  def auto_resolve_stale(now \\ Clock.now()) do
    hours =
      case Settings.get("sos.auto_resolve_hours", 24) do
        h when is_integer(h) and h > 0 -> h
        _ -> div(@auto_resolve_after_s, 3600)
      end

    cutoff = DateTime.add(now, -hours * 3600)

    from(e in SosEvent, where: e.status in @open and e.inserted_at < ^cutoff)
    |> Repo.all()
    |> Enum.map(&resolve(&1, :system))
    |> length()
  end

  @doc """
  Privacy retention: deletes the location trail of SOS events closed more than
  `retention.sos_location_days` (system_config, default 90) days ago and clears their
  last location.
  """
  def purge_old_locations(now \\ Clock.now()) do
    days =
      case Settings.get("retention.sos_location_days", 90) do
        n when is_integer(n) and n > 0 -> n
        _ -> 90
      end

    cutoff = DateTime.add(now, -days * 86_400)

    closed_ids =
      from e in SosEvent,
        where:
          e.status in ["resolved", "cancelled"] and
            coalesce(e.resolved_at, e.cancelled_at) < ^cutoff,
        select: e.id

    {n, _} =
      from(l in SosLocation, where: l.sos_event_id in subquery(closed_ids)) |> Repo.delete_all()

    from(e in SosEvent, where: e.id in subquery(closed_ids) and not is_nil(e.geo))
    |> Repo.update_all(set: [geo: nil, accuracy_m: nil])

    from(r in Responder, where: r.sos_event_id in subquery(closed_ids) and not is_nil(r.geo))
    |> Repo.update_all(set: [geo: nil])

    {:ok, n}
  end

  # ------------------------------------------------------------------ alerts (recipients)

  def get_alert(id) do
    case Integer.parse(to_string(id)) do
      {id, ""} -> Repo.get(SosAlert, id)
      _ -> nil
    end
  end

  def list_alerts(%User{} = user, params),
    do: SosBharat.Pagination.by_id_desc(alerts_query(user, params), params)

  @doc false
  def alerts_query(%User{id: uid}, params) do
    q =
      from a in SosAlert,
        join: e in SosEvent,
        on: e.id == a.sos_event_id,
        where: a.recipient_id == ^uid,
        preload: [sos_event: e]

    case params["status"] || "open" do
      "all" ->
        q

      "past" ->
        where(
          q,
          [a, e],
          a.status not in ["sent", "seen", "accepted"] or e.status != "active"
        )

      _ ->
        where(q, [a, e], a.status in ["sent", "seen", "accepted"] and e.status == "active")
    end
  end

  def unread_count(%User{id: uid}) do
    Repo.one(
      from a in SosAlert,
        join: e in SosEvent,
        on: e.id == a.sos_event_id,
        where: a.recipient_id == ^uid and a.status == "sent" and e.status == "active",
        select: count(a.id)
    )
  end

  def mark_seen(%SosAlert{status: "sent"} = a),
    do: a |> Ecto.Changeset.change(status: "seen", seen_at: Clock.now()) |> Repo.update()

  def mark_seen(%SosAlert{} = a), do: {:ok, a}

  def decline(%SosAlert{status: s} = a) when s in ["sent", "seen"],
    do:
      a
      |> Ecto.Changeset.change(status: "declined", responded_at: Clock.now())
      |> Repo.update()

  def decline(%SosAlert{}),
    do: {:error, {:conflict, "invalid_alert_state", "This alert can't be declined now."}}

  @doc "Accept: the recipient becomes a responder. Returns `%{alert, event, media}`."
  def accept(%SosAlert{} = alert, %User{} = user) do
    now = Clock.now()

    Repo.transaction(fn ->
      event =
        Repo.one(from e in SosEvent, where: e.id == ^alert.sos_event_id, lock: "FOR UPDATE")

      alert = Repo.get!(SosAlert, alert.id)

      cond do
        event.status != "active" ->
          Repo.rollback({:conflict, "sos_closed", "This SOS is no longer active."})

        alert.status == "accepted" ->
          {alert, event, false}

        alert.status in ["sent", "seen"] ->
          alert =
            alert
            |> Ecto.Changeset.change(status: "accepted", responded_at: now)
            |> Repo.update!()

          Repo.insert!(%Responder{sos_event_id: event.id, user_id: user.id, accepted_at: now},
            on_conflict: :nothing,
            conflict_target: [:sos_event_id, :user_id]
          )

          event =
            event
            |> Ecto.Changeset.change(accepted_count: event.accepted_count + 1)
            |> Repo.update!()

          {alert, event, true}

        true ->
          Repo.rollback({:conflict, "invalid_alert_state", "This alert is #{alert.status}."})
      end
    end)
    |> case do
      {:ok, {alert, event, new?}} ->
        if new?, do: after_accept(event, user)
        {:ok, media} = media_token(event, user)
        {:ok, %{alert: alert, event: event, media: media}}

      error ->
        error
    end
  end

  defp after_accept(event, user) do
    Rewards.award(user.id, "sos_accepted", {"sos_event", event.id})
    AuditLog.record({:user, user.id}, "sos.accepted", {:sos_event, event.id})
    broadcast_status(event)
    broadcast_responder(event, user.id)

    Notifications.push(
      event.user_id,
      "Help is coming",
      "#{user.name || "A responder"} accepted your SOS",
      %{type: "sos_update", sos_event_id: event.id, route: "/sos-events/#{event.id}"},
      sos: :quiet
    )
  end

  @doc "Responder progress: en_route | arrived | done, with optional position and ETA."
  def update_responder(%SosAlert{} = alert, %User{} = user, params) do
    with {:ok, r} <- fetch_responder(alert.sos_event_id, user.id),
         {:ok, geo} <- optional_geo(params),
         {:ok, status} <- responder_status(params["status"]) do
      now = Clock.now()

      changes =
        [
          status && {:status, status},
          (status == "arrived" and is_nil(r.arrived_at)) && {:arrived_at, now},
          status == "done" && {:done_at, now},
          geo && {:geo, geo},
          (is_integer(params["eta_s"]) and params["eta_s"] >= 0) && {:eta_s, params["eta_s"]}
        ]
        |> Enum.filter(& &1)

      r = r |> Ecto.Changeset.change(changes) |> Repo.update!()
      event = Repo.get!(SosEvent, r.sos_event_id)
      broadcast_responder(event, user.id)

      if status == "arrived" do
        Notifications.push(
          event.user_id,
          "Responder arrived",
          "#{user.name || "A responder"} has arrived",
          %{type: "sos_update", sos_event_id: event.id, route: "/sos-events/#{event.id}"},
          sos: :quiet
        )
      end

      {:ok, r}
    end
  end

  defp fetch_responder(event_id, user_id) do
    case Repo.get_by(Responder, sos_event_id: event_id, user_id: user_id) do
      nil -> {:error, {:conflict, "not_responder", "Accept the alert first."}}
      r -> {:ok, r}
    end
  end

  defp responder_status(s) when s in [nil, "en_route", "arrived", "done"], do: {:ok, s}

  defp responder_status(_),
    do: {:error, {:validation, %{status: ["must be en_route, arrived or done"]}}}

  # ------------------------------------------------------------------ feedback

  def feedback_targets(%SosEvent{} = e) do
    if e.status != "resolved" do
      {:error, {:conflict, "sos_not_resolved", "Feedback opens after the SOS is resolved."}}
    else
      rows =
        from(r in Responder,
          join: u in assoc(r, :user),
          left_join: f in SosFeedback,
          on: f.sos_event_id == r.sos_event_id and f.receiver_id == r.user_id,
          where: r.sos_event_id == ^e.id,
          order_by: r.accepted_at,
          select: %{
            user_id: u.id,
            name: u.name,
            sos_id: u.sos_id,
            avatar_key: u.avatar_key,
            show_full_name: u.show_full_name,
            is_ambassador: u.is_ambassador,
            status: r.status,
            rating: f.rating,
            text: f.text
          }
        )
        |> Repo.all()

      {:ok, rows}
    end
  end

  def give_feedback(%SosEvent{} = e, %User{} = user, items) when is_list(items) do
    with {:ok, _} <- feedback_targets(e) do
      responder_ids =
        Repo.all(from r in Responder, where: r.sos_event_id == ^e.id, select: r.user_id)
        |> MapSet.new()

      Repo.transaction(fn ->
        Enum.map(items, &save_feedback(e, user, responder_ids, &1))
      end)
    end
  end

  def give_feedback(_e, _u, _),
    do: {:error, {:validation, %{items: ["must be a non-empty list"]}}}

  defp save_feedback(e, user, responder_ids, item) when is_map(item) do
    receiver = item["receiver_id"]

    unless MapSet.member?(responder_ids, receiver) do
      Repo.rollback({:validation, %{receiver_id: ["did not respond to this SOS"]}})
    end

    existing =
      Repo.get_by(SosFeedback, sos_event_id: e.id, receiver_id: receiver) ||
        %SosFeedback{sos_event_id: e.id, giver_id: user.id, receiver_id: receiver}

    case existing |> SosFeedback.changeset(item) |> Repo.insert_or_update() do
      {:ok, f} ->
        if f.rating >= 4, do: Rewards.award(receiver, "sos_helped", {"sos_event", e.id})
        f

      {:error, cs} ->
        Repo.rollback(cs)
    end
  end

  defp save_feedback(_e, _u, _ids, _item),
    do: Repo.rollback({:validation, %{items: ["must be objects"]}})

  # ------------------------------------------------------------------ calls

  @doc """
  Who may call whom: within an SOS, the owner ↔ everyone who may view it (contacts, alert
  recipients, responders); without an SOS, people linked as emergency contacts.
  """
  def call_allowed?(a, b, nil) do
    Repo.exists?(
      from c in EmergencyContact,
        where:
          c.status != "declined" and
            ((c.user_id == ^a and c.contact_user_id == ^b) or
               (c.user_id == ^b and c.contact_user_id == ^a))
    )
  end

  def call_allowed?(a, b, sos_id) do
    case Repo.get(SosEvent, sos_id) do
      # The raiser of a remote SOS ↔ that event's responders (§8.4).
      %SosEvent{raised_by_id: ^a} = e when not is_nil(a) and e.user_id != b ->
        SosEvent.open?(e) and responder?(e.id, b)

      %SosEvent{raised_by_id: ^b} = e when not is_nil(b) and e.user_id != a ->
        SosEvent.open?(e) and responder?(e.id, a)

      %SosEvent{user_id: ^a} = e ->
        SosEvent.open?(e) and Policy.sos_viewer?(e, b)

      %SosEvent{user_id: ^b} = e ->
        SosEvent.open?(e) and Policy.sos_viewer?(e, a)

      _ ->
        false
    end
  end

  defp responder?(event_id, uid),
    do:
      Repo.exists?(from r in Responder, where: r.sos_event_id == ^event_id and r.user_id == ^uid)

  # ------------------------------------------------------------------ realtime

  @admin_events %{
    "status" => "event_updated",
    "location" => "location",
    "responder" => "responder"
  }

  def broadcast(%SosEvent{id: id}, event, payload) do
    SosBharatWeb.Endpoint.broadcast("sos:#{id}", event, payload)

    if admin_event = @admin_events[event] do
      SosBharatWeb.Endpoint.broadcast(
        "admin:sos",
        admin_event,
        Map.put(payload, :sos_event_id, id)
      )
    end

    :ok
  end

  def broadcast_status(%SosEvent{} = e) do
    broadcast(e, "status", %{
      status: e.status,
      escalation_level: e.escalation_level,
      escalate_at: e.escalate_at
    })

    broadcast(e, "counts", %{informed: e.informed_count, accepted: e.accepted_count})
  end

  defp broadcast_responder(%SosEvent{} = e, user_id) do
    case Repo.one(
           from r in Responder,
             join: u in assoc(r, :user),
             where: r.sos_event_id == ^e.id and r.user_id == ^user_id,
             select: {r, u}
         ) do
      {r, u} ->
        name = SosBharat.Accounts.User.first_name(u)
        loc = SosBharat.Geo.to_map(r.geo) || %{}

        broadcast(e, "responder", %{
          id: r.id,
          user_id: user_id,
          name: name,
          status: r.status,
          lat: loc[:lat],
          lng: loc[:lng],
          eta_s: r.eta_s
        })

      nil ->
        :ok
    end
  end

  @doc "Channel: a responder streams their position (policy checked by the channel)."
  def responder_location(%SosEvent{} = e, user_id, params) do
    with {:ok, geo} <- required_geo(params),
         {:ok, r} <- fetch_responder(e.id, user_id) do
      eta = if is_integer(params["eta_s"]), do: params["eta_s"], else: r.eta_s
      r |> Ecto.Changeset.change(geo: geo, eta_s: eta) |> Repo.update!()
      broadcast_responder(e, user_id)
      :ok
    end
  end

  # ------------------------------------------------------------------ media jobs

  def close_room_now(event_id) do
    case Repo.get(SosEvent, event_id) do
      %SosEvent{media_room: room} = e when is_binary(room) ->
        rs = SosBharat.Media.LiveKit.RoomService.impl()
        if e.egress_id, do: rs.stop_egress(e.egress_id)
        rs.delete_room(room)

      _ ->
        :ok
    end
  end

  def start_recording(event_id) do
    case Repo.get(SosEvent, event_id) do
      %SosEvent{status: "active", media_room: room, egress_id: nil} = e when is_binary(room) ->
        # A random name: the bucket's CDN may be public, a recording must not be guessable.
        key =
          SosBharat.Media.Storage.key_prefix() <>
            "sos_recording/#{e.user_id}/#{e.id}-#{Ecto.UUID.generate()}.mp4"

        case SosBharat.Media.LiveKit.RoomService.impl().start_egress(room, key) do
          {:ok, egress_id} ->
            e |> Ecto.Changeset.change(egress_id: egress_id, recording_key: key) |> Repo.update!()
            :ok

          {:error, reason} ->
            Logger.warning("egress start failed for sos #{e.id}: #{inspect(reason)}")
            {:error, reason}
        end

      _ ->
        :ok
    end
  end
end
