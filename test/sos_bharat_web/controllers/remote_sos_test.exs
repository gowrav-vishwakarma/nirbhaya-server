defmodule SosBharatWeb.RemoteSosTest do
  @moduledoc "§8 Raise SOS for someone."
  use SosBharatWeb.ConnCase, async: false

  alias SosBharat.{Accounts, AuditLog, Repo}
  alias SosBharat.Notifications.Workers.PushWorker
  alias SosBharat.Safety.{Responder, SosAlert, SosEvent, Sos}

  import Ecto.Query

  @phone_pattern ~r/(?<![\d.])(?:\+?91[\s-]?)?[6-9]\d{9}(?![\d.])/

  setup %{conn: conn} do
    mom = user(name: "Kamla Devi")
    son = user(name: "Rohit Devi")
    daughter = user(name: "Sita Devi")
    stranger = user(name: "Stranger")
    vol = user(name: "Volunteer Vinod", is_volunteer: true)
    place(vol, 0.002, 0.0)
    home = place(mom, 0.0, 0.0, %{name: "Home"})

    c_son = contact(mom, son, %{relationship: "son"})
    contact(mom, daughter, %{relationship: "daughter"})

    %{
      conn: conn,
      mom: mom,
      son: son,
      daughter: daughter,
      stranger: stranger,
      vol: vol,
      home: home,
      c_son: c_son,
      cmom: auth(conn, mom),
      cson: auth(conn, son),
      cdau: auth(conn, daughter),
      cstr: auth(conn, stranger),
      cvol: auth(conn, vol)
    }
  end

  defp trust(%{cmom: cmom, c_son: c}, flags \\ %{can_raise_sos: true, share_last_location: true}) do
    cmom |> patch(~p"/api/v1/me/contacts/#{c.id}", flags) |> json_response(200)
  end

  defp raise_for(conn, person, params \\ %{}, key \\ nil) do
    conn
    |> put_req_header("idempotency-key", key || "remote-#{System.unique_integer([:positive])}")
    |> post(
      ~p"/api/v1/sos-events",
      Map.merge(
        %{
          for_user_id: person.id,
          location_source: "home_place",
          threat: "medical",
          note: "Seen on CCTV: fell in the kitchen"
        },
        params
      )
    )
  end

  defp audits(action),
    do: Repo.all(from a in AuditLog, where: a.action == ^action)

  describe "permission (§8.1)" do
    test "only the person sets it, only for accepted on-app contacts; audit + notify", ctx do
      %{cmom: cmom, cson: cson, son: son, mom: mom, c_son: c_son} = ctx

      # The contact can't grant it to themselves.
      cson
      |> patch(~p"/api/v1/me/contacts/#{c_son.id}", %{can_raise_sos: true})
      |> problem(404)

      # A phone-only contact can't be trusted.
      off_app =
        cmom
        |> post(~p"/api/v1/me/contacts", %{name: "Neighbour", phone: "+919812345678"})
        |> json_response(201)

      cmom
      |> patch(~p"/api/v1/me/contacts/#{off_app["id"]}", %{can_raise_sos: true})
      |> problem(422, "contact_not_accepted")

      # Sharing without trust is forced off.
      body = trust(ctx, %{share_last_location: true})
      assert body["share_last_location"] == false and body["can_raise_sos"] == false

      body = trust(ctx)
      assert body["can_raise_sos"] and body["share_last_location"]
      assert [%{actor_id: mid}] = audits("contact.trust_granted")
      assert mid == mom.id
      assert_enqueued(worker: PushWorker, args: %{"user_id" => son.id})

      assert [row] =
               cson |> get(~p"/api/v1/me/trusted-by") |> json_response(200) |> Map.get("data")

      assert row["user"]["id"] == mom.id
      assert row["contact_id"] == c_son.id
      assert row["relationship"] == "son"
      assert row["home_place_name"] == "Home"
      assert row["has_last_location"] == false
      refute Map.has_key?(row["user"], "phone")

      body = trust(ctx, %{can_raise_sos: false})
      refute body["can_raise_sos"] or body["share_last_location"]
      assert [_] = audits("contact.trust_revoked")
      assert [] = cson |> get(~p"/api/v1/me/trusted-by") |> json_response(200) |> Map.get("data")
    end

    test "matrix: stranger, pending contact, untrusted contact, unknown user → 404", ctx do
      %{mom: mom, stranger: stranger, cstr: cstr, cson: cson, cdau: cdau, daughter: daughter} =
        ctx

      # Not trusted yet.
      raise_for(cson, mom) |> problem(404)
      # Not a contact at all.
      raise_for(cstr, mom) |> problem(404)
      # Pending contact with the flag set in the DB (e.g. later un-accepted).
      pending = contact(mom, stranger, %{status: "pending", can_raise_sos: true})
      assert pending.can_raise_sos
      raise_for(cstr, mom) |> problem(404)
      # Trusted the other way round doesn't count.
      contact(daughter, mom, %{can_raise_sos: true})
      raise_for(cdau, mom) |> problem(404)
      # Unknown or garbage ids.
      raise_for(cson, %{id: 0}) |> problem(404)
      raise_for(cson, %{id: "abc"}) |> problem(404)
      assert Repo.aggregate(SosEvent, :count) == 0
    end

    test "401 without a token", %{conn: conn, mom: mom} do
      raise_for(conn, mom) |> problem(401)
    end
  end

  describe "last known location (§8.2)" do
    test "stored only when shared, at most every 10 min; last_known needs < 24 h", ctx do
      %{cmom: cmom, cson: cson, mom: mom} = ctx

      cmom
      |> put(~p"/api/v1/me/last-location", %{lat: base_lat(), lng: base_lng(), accuracy_m: 20})
      |> problem(422, "location_sharing_off")

      trust(ctx, %{can_raise_sos: true, share_last_location: false})

      cmom
      |> put(~p"/api/v1/me/last-location", %{lat: base_lat(), lng: base_lng()})
      |> problem(422, "location_sharing_off")

      raise_for(cson, mom, %{location_source: "last_known"})
      |> problem(422, "last_location_unavailable")

      trust(ctx)

      cmom |> put(~p"/api/v1/me/last-location", %{lat: 91, lng: 0}) |> problem(422)

      assert %{"stored" => true} =
               cmom
               |> put(~p"/api/v1/me/last-location", %{
                 lat: base_lat() + 0.01,
                 lng: base_lng(),
                 accuracy_m: 20
               })
               |> json_response(200)

      assert %{"stored" => false} =
               cmom
               |> put(~p"/api/v1/me/last-location", %{lat: base_lat(), lng: base_lng()})
               |> json_response(200)

      [row] = cson |> get(~p"/api/v1/me/trusted-by") |> json_response(200) |> Map.get("data")
      assert row["has_last_location"] and row["last_location_age_s"] >= 0

      # Older than 24 h: not usable, and not reported.
      old = DateTime.add(DateTime.utc_now(), -25 * 3600)

      Repo.update_all(from(u in SosBharat.Accounts.User, where: u.id == ^mom.id),
        set: [last_location_at: old]
      )

      [row] = cson |> get(~p"/api/v1/me/trusted-by") |> json_response(200) |> Map.get("data")
      refute row["has_last_location"]
      assert row["last_location_age_s"] == nil

      raise_for(cson, mom, %{location_source: "last_known"})
      |> problem(422, "last_location_unavailable")

      Repo.update_all(from(u in SosBharat.Accounts.User, where: u.id == ^mom.id),
        set: [last_location_at: DateTime.utc_now()]
      )

      body = raise_for(cson, mom, %{location_source: "last_known"}) |> json_response(201)
      assert body["sos_event"]["location_source"] == "last_known"
      e = Repo.get!(SosEvent, body["sos_event"]["id"])
      assert_in_delta elem(e.geo.coordinates, 1), base_lat() + 0.01, 1.0e-6
    end

    test "purged after 7 days and on deletion request", ctx do
      %{cmom: cmom, mom: mom} = ctx
      trust(ctx)

      cmom
      |> put(~p"/api/v1/me/last-location", %{lat: base_lat(), lng: base_lng()})
      |> json_response(200)

      assert {:ok, 0} = Accounts.purge_last_locations()

      assert {:ok, 1} =
               Accounts.purge_last_locations(DateTime.add(DateTime.utc_now(), 8 * 86_400))

      assert is_nil(Repo.get!(SosBharat.Accounts.User, mom.id).last_location)
    end

    test "map_pick and home_place validation", ctx do
      %{cson: cson, mom: mom, home: home} = ctx
      trust(ctx)

      raise_for(cson, mom, %{location_source: "map_pick"}) |> problem(422)
      raise_for(cson, mom, %{location_source: "teleport"}) |> problem(422)
      raise_for(cson, mom, %{place_id: home.id + 1000}) |> problem(422)
      raise_for(cson, mom, %{note: String.duplicate("x", 501)}) |> problem(422)

      body =
        raise_for(cson, mom, %{location_source: "map_pick", lat: base_lat(), lng: base_lng()})
        |> json_response(201)

      assert body["sos_event"]["location_source"] == "map_pick"
    end
  end

  describe "raising it (§8.3)" do
    test "the event, the fan-out with notify_nearby_now, texts and the person's push", ctx do
      %{cson: cson, mom: mom, son: son, daughter: daughter, vol: vol} = ctx
      trust(ctx)

      key = "remote-key-0001"
      c1 = raise_for(cson, mom, %{}, key)
      body = json_response(c1, 201)
      assert get_resp_header(c1, "idempotent-replayed") == ["false"]
      ev = body["sos_event"]
      assert ev["status"] == "active"
      assert ev["location_source"] == "home_place"
      assert ev["raised_by"]["id"] == son.id
      refute Map.has_key?(body, "media")

      # Replay: same event, 200.
      c2 = raise_for(cson, mom, %{}, key)
      assert json_response(c2, 200)["sos_event"]["id"] == ev["id"]
      assert get_resp_header(c2, "idempotent-replayed") == ["true"]

      e = Repo.get!(SosEvent, ev["id"])
      assert e.user_id == mom.id and e.raised_by_id == son.id and not e.contacts_only
      assert [_] = audits("sos.raised_for")

      # The person's own high-priority push: they may be in danger, so without a sound.
      assert_enqueued(
        worker: PushWorker,
        args: %{
          "user_id" => mom.id,
          "sos" => "quiet",
          "data" => %{"type" => "sos_raised_for_you"}
        }
      )

      {:ok, _} = Sos.alert_contacts(e.id)

      recipients =
        Repo.all(
          from a in SosAlert, where: a.sos_event_id == ^e.id, select: {a.recipient_id, a.kind}
        )

      assert {daughter.id, "contact"} in recipients
      assert {vol.id, "volunteer"} in recipients
      refute Enum.any?(recipients, fn {id, _} -> id in [son.id, mom.id] end)

      [job] = all_enqueued(worker: PushWorker, args: %{"user_id" => daughter.id})
      assert job.args["body"] =~ "raised by Rohit D. (son): Seen on CCTV"
      assert job.args["body"] =~ "may not be able to answer"
      [job] = all_enqueued(worker: PushWorker, args: %{"user_id" => vol.id})
      assert job.args["body"] =~ "Raised by a family member"
    end

    test "notify_nearby_now: false alerts contacts only and keeps the escalation timer", ctx do
      %{cson: cson, mom: mom, vol: vol, daughter: daughter} = ctx
      trust(ctx)

      id =
        raise_for(cson, mom, %{notify_nearby_now: false})
        |> json_response(201)
        |> get_in(["sos_event", "id"])

      {:ok, _} = Sos.alert_contacts(id)

      recipients =
        Repo.all(from a in SosAlert, where: a.sos_event_id == ^id, select: a.recipient_id)

      assert recipients == [daughter.id]
      refute vol.id in recipients

      assert_enqueued(
        worker: SosBharat.Safety.Workers.SosEscalate,
        args: %{"sos_event_id" => id, "level" => 2}
      )

      raise_for(cson, mom, %{notify_nearby_now: "yes"}) |> json_response(200)
    end

    test "one open SOS per person: return the open one (200)", ctx do
      %{cson: cson, mom: mom, son: son} = ctx
      trust(ctx)
      own = sos_event(mom)

      body = raise_for(cson, mom) |> json_response(200)
      assert body["existing"] == true
      assert body["sos_event"]["id"] == own.id
      assert Repo.aggregate(SosEvent, :count) == 1
      # The person's own SOS is never superseded by a remote one.
      assert Repo.get!(SosEvent, own.id).status == "active"
      refute Repo.get!(SosEvent, own.id).raised_by_id == son.id
    end

    test "rate limits: 3 per person per 24 h, 10 per raiser per day", ctx do
      %{cson: cson, mom: mom, son: son} = ctx
      trust(ctx)

      for _ <- 1..3 do
        id = raise_for(cson, mom) |> json_response(201) |> get_in(["sos_event", "id"])
        cson |> post(~p"/api/v1/sos-events/#{id}/cancel") |> json_response(200)
      end

      raise_for(cson, mom) |> problem(429, "remote_sos_limit")

      # 10 a day across people.
      Repo.delete_all(SosEvent)

      for _ <- 1..10 do
        other = user()
        sos_event(other, %{raised_by_id: son.id, status: "cancelled"})
      end

      raise_for(cson, mom) |> problem(429, "remote_sos_limit")
    end
  end

  describe "the raiser as coordinator (§8.4)" do
    setup ctx do
      trust(ctx)
      id = raise_for(ctx.cson, ctx.mom) |> json_response(201) |> get_in(["sos_event", "id"])
      {:ok, _} = Sos.alert_contacts(id)
      %{id: id}
    end

    test "views like the owner; notes; escalate; resolve with outcome", ctx do
      %{cson: cson, cmom: cmom, cdau: cdau, cstr: cstr, id: id, son: son, mom: mom} = ctx

      d = cson |> get(~p"/api/v1/sos-events/#{id}") |> json_response(200)
      assert d["raised_by"]["id"] == son.id
      assert d["raised_by"]["relationship"] == "son"
      assert d["note"] =~ "CCTV"

      # The way back to it from the family list, for every trusted contact.
      open = fn conn ->
        [row] = conn |> get(~p"/api/v1/me/trusted-by") |> json_response(200) |> Map.get("data")
        row["open_sos_event_id"]
      end

      assert open.(cson) == id

      # Notes by the raiser and the person: appended with author and time.
      %{"notes" => [n1]} =
        cson
        |> patch(~p"/api/v1/sos-events/#{id}", %{note: "Ambulance called"})
        |> json_response(200)

      assert n1["by"] == son.id and n1["text"] == "Ambulance called" and n1["at"]
      cson |> patch(~p"/api/v1/sos-events/#{id}", %{threat: "fire"}) |> problem(422)

      cson
      |> patch(~p"/api/v1/sos-events/#{id}", %{note: String.duplicate("x", 501)})
      |> problem(422)

      %{"notes" => [_, n2]} =
        cmom |> patch(~p"/api/v1/sos-events/#{id}", %{note: "Here"}) |> json_response(200)

      assert n2["by"] == mom.id

      # Another contact may view and escalate, but not add notes or resolve.
      cdau |> patch(~p"/api/v1/sos-events/#{id}", %{note: "x"}) |> problem(403)
      cdau |> post(~p"/api/v1/sos-events/#{id}/resolve") |> problem(403)
      cstr |> get(~p"/api/v1/sos-events/#{id}") |> problem(404)

      assert %{"level" => 3} =
               cson |> post(~p"/api/v1/sos-events/#{id}/escalate") |> json_response(200)

      # The raiser can't publish media or move the location.
      cson |> post(~p"/api/v1/sos-events/#{id}/locations", %{lat: 1, lng: 1}) |> problem(403)
      cson |> post(~p"/api/v1/sos-events/#{id}/owner-ok") |> problem(403)

      %{"token" => _} =
        cson |> post(~p"/api/v1/sos-events/#{id}/media-token") |> json_response(200)

      refute Sos.media_token(Repo.get!(SosEvent, id), son)
             |> elem(1)
             |> Map.get(:can_publish, false)

      cson |> post(~p"/api/v1/sos-events/#{id}/resolve", %{outcome: "teleported"}) |> problem(422)

      body =
        cson
        |> post(~p"/api/v1/sos-events/#{id}/resolve", %{
          outcome: "hospital",
          text: "City hospital"
        })
        |> json_response(200)

      assert body["status"] == "resolved" and body["outcome"] == "hospital"
      assert body["outcome_text"] == "City hospital"
      assert open.(cson) == nil

      # Either can rate afterwards.
      assert cson |> get(~p"/api/v1/sos-events/#{id}/feedback-targets") |> json_response(200)
      assert cmom |> get(~p"/api/v1/sos-events/#{id}/feedback-targets") |> json_response(200)
    end

    test "the person's I'm OK cancels and tells everyone", ctx do
      %{cmom: cmom, id: id, son: son, daughter: daughter} = ctx

      body = cmom |> post(~p"/api/v1/sos-events/#{id}/owner-ok") |> json_response(200)
      assert body["status"] == "cancelled"
      assert [_] = audits("sos.owner_ok")

      for uid <- [son.id, daughter.id] do
        assert Enum.any?(
                 all_enqueued(worker: PushWorker, args: %{"user_id" => uid}),
                 &(&1.args["title"] =~ "is OK")
               ),
               "user #{uid} not told"
      end

      cmom |> post(~p"/api/v1/sos-events/#{id}/owner-ok") |> problem(409, "sos_closed")
    end

    test "the person's I need help: note, raiser told, owner gets media", ctx do
      %{cmom: cmom, id: id, son: son} = ctx
      body = cmom |> post(~p"/api/v1/sos-events/#{id}/need-help") |> json_response(200)
      assert %{"token" => _, "room" => _} = body["media"]
      assert [%{"text" => "I need help"}] = body["sos_event"]["notes"]

      assert Enum.any?(
               all_enqueued(worker: PushWorker, args: %{"user_id" => son.id}),
               &(&1.args["title"] =~ "needs help")
             )
    end

    test "the raiser can call responders but not unrelated users", ctx do
      %{cson: cson, id: id, vol: vol, stranger: stranger, cvol: cvol, son: son} = ctx

      cson
      |> post(~p"/api/v1/calls", %{callee_id: vol.id, sos_event_id: id})
      |> problem(403)

      Repo.insert!(%Responder{sos_event_id: id, user_id: vol.id, accepted_at: DateTime.utc_now()})

      assert cson
             |> post(~p"/api/v1/calls", %{callee_id: vol.id, sos_event_id: id})
             |> json_response(201)

      assert cvol
             |> post(~p"/api/v1/calls", %{callee_id: son.id, sos_event_id: id})
             |> json_response(201)

      cson
      |> post(~p"/api/v1/calls", %{callee_id: stranger.id, sos_event_id: id})
      |> problem(403)
    end

    test "privacy sweep: no phones in what the raiser, contacts and volunteers see", ctx do
      %{
        cson: cson,
        cdau: cdau,
        cvol: cvol,
        id: id,
        vol: vol,
        mom: mom,
        son: son,
        daughter: daughter
      } =
        ctx

      Repo.insert!(%Responder{sos_event_id: id, user_id: vol.id, accepted_at: DateTime.utc_now()})
      cson |> patch(~p"/api/v1/sos-events/#{id}", %{note: "On my way"}) |> json_response(200)

      [alert] = cvol |> get(~p"/api/v1/me/sos-alerts") |> json_response(200) |> Map.get("data")
      assert alert["sos_event"]["raised_remotely"] == true

      vd = cvol |> get(~p"/api/v1/sos-events/#{id}") |> json_response(200)
      # Volunteers see the raiser's first name and relationship only.
      assert vd["raised_by"] == %{"first_name" => "Rohit", "relationship" => "son"}

      responses = [
        cson |> get(~p"/api/v1/sos-events/#{id}"),
        cson |> get(~p"/api/v1/me/trusted-by"),
        cdau |> get(~p"/api/v1/sos-events/#{id}"),
        cdau |> get(~p"/api/v1/me/sos-alerts"),
        cvol |> get(~p"/api/v1/sos-events/#{id}"),
        cvol |> get(~p"/api/v1/me/sos-alerts"),
        cson |> post(~p"/api/v1/sos-events/#{id}/escalate")
      ]

      for resp <- responses, other <- [mom, son, daughter, vol] do
        assert resp.status in 200..299, "#{resp.request_path} → #{resp.status}: #{resp.resp_body}"
        refute resp.resp_body =~ String.slice(other.phone, -10, 10), "#{resp.request_path} leaks"
        refute resp.resp_body =~ @phone_pattern, "#{resp.request_path} has a phone-like number"
      end
    end

    test "admin list filters remote SOS and shows raised_by", ctx do
      %{conn: conn, id: id, son: son, mom: mom} = ctx
      own = sos_event(user())
      ca = admin_auth(conn, admin())

      [row] =
        ca
        |> get(~p"/api/v1/admin/sos-events", %{remote: "true"})
        |> json_response(200)
        |> Map.get("data")

      assert row["id"] == id and row["raised_by"]["id"] == son.id
      assert row["location_source"] == "home_place"

      ids =
        ca
        |> get(~p"/api/v1/admin/sos-events", %{remote: "false"})
        |> json_response(200)
        |> Map.get("data")
        |> Enum.map(& &1["id"])

      assert own.id in ids and id not in ids
      assert mom.id
    end
  end
end
