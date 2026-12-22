defmodule SosBharatWeb.SafetyControllerTest do
  use SosBharatWeb.ConnCase, async: false

  setup %{conn: conn} do
    a = user(name: "A")
    b = user(name: "B")
    %{a: a, b: b, ca: auth(conn, a), cb: auth(conn, b), conn: conn}
  end

  describe "contacts" do
    test "CRUD, own phone, max and request flow", %{a: a, b: b, ca: ca, cb: cb} do
      c = ca |> post(~p"/api/v1/me/contacts", %{name: "B", phone: b.phone}) |> json_response(201)
      assert c["on_app"] == true
      ca |> post(~p"/api/v1/me/contacts", %{name: "me", phone: a.phone}) |> problem(422)
      ca |> post(~p"/api/v1/me/contacts", %{name: "dup", phone: b.phone}) |> problem(422)
      ca |> post(~p"/api/v1/me/contacts", %{name: "x"}) |> problem(422)

      assert [%{"id" => req_id}] =
               cb
               |> get(~p"/api/v1/me/contact-requests")
               |> json_response(200)
               |> Map.fetch!("data")

      assert %{"status" => "accepted"} =
               cb |> post(~p"/api/v1/me/contact-requests/#{req_id}/accept") |> json_response(200)

      assert %{"name" => "Bee"} =
               ca
               |> patch(~p"/api/v1/me/contacts/#{c["id"]}", %{name: "Bee"})
               |> json_response(200)

      assert ca |> delete(~p"/api/v1/me/contacts/#{c["id"]}") |> response(204)
    end

    test "user B can't read, change or delete A's contacts", %{a: a, b: b, ca: ca, cb: cb} do
      other = user()

      c =
        ca
        |> post(~p"/api/v1/me/contacts", %{name: "O", phone: other.phone})
        |> json_response(201)

      assert [] = cb |> get(~p"/api/v1/me/contacts") |> json_response(200) |> Map.fetch!("data")
      cb |> patch(~p"/api/v1/me/contacts/#{c["id"]}", %{name: "x"}) |> problem(404)
      cb |> delete(~p"/api/v1/me/contacts/#{c["id"]}") |> problem(404)
      # B can't accept a request addressed to someone else.
      cb |> post(~p"/api/v1/me/contact-requests/#{c["id"]}/accept") |> problem(404)
      _ = {a, b}
    end

    test "max 10 contacts", %{ca: ca} do
      for _ <- 1..10,
          do:
            ca
            |> post(~p"/api/v1/me/contacts", %{name: "n", phone: unique_phone()})
            |> json_response(201)

      ca |> post(~p"/api/v1/me/contacts", %{name: "n", phone: unique_phone()}) |> problem(422)
    end
  end

  describe "places" do
    test "max 3, 500 m apart, ownership", %{ca: ca, cb: cb} do
      lat = base_lat()
      lng = base_lng()

      p =
        ca
        |> post(~p"/api/v1/me/places", %{name: "Home", lat: lat, lng: lng})
        |> json_response(201)

      body =
        ca
        |> post(~p"/api/v1/me/places", %{name: "Near", lat: lat + 0.001, lng: lng})
        |> problem(422)

      assert body["code"] == "place_too_close"

      ca
      |> post(~p"/api/v1/me/places", %{name: "Work", lat: lat + 0.01, lng: lng})
      |> json_response(201)

      ca
      |> post(~p"/api/v1/me/places", %{name: "Gym", lat: lat + 0.02, lng: lng})
      |> json_response(201)

      ca |> post(~p"/api/v1/me/places", %{name: "Far", lat: lat + 0.05, lng: lng}) |> problem(422)
      ca |> post(~p"/api/v1/me/places", %{name: "Bad", lat: 999, lng: lng}) |> problem(422)

      cb |> patch(~p"/api/v1/me/places/#{p["id"]}", %{name: "x"}) |> problem(404)
      cb |> delete(~p"/api/v1/me/places/#{p["id"]}") |> problem(404)
      assert ca |> delete(~p"/api/v1/me/places/#{p["id"]}") |> response(204)
    end

    test "volunteers nearby are anonymised", %{ca: ca} do
      v = user(is_volunteer: true, profession: "Doctor")
      place(v, 0.003, 0.0)

      rows =
        ca
        |> get(~p"/api/v1/volunteers/nearby", %{lat: base_lat(), lng: base_lng(), radius_m: 1000})
        |> json_response(200)
        |> Map.fetch!("data")

      assert [row] = rows
      assert Map.keys(row) |> Enum.sort() == ~w(bearing_deg distance_m points profession)
      assert row["profession"] == "Doctor"

      ca
      |> get(~p"/api/v1/volunteers/nearby", %{lat: base_lat(), lng: base_lng(), radius_m: 99_999})
      |> problem(422)
    end
  end

  describe "SOS" do
    defp create(conn, key, params \\ %{}) do
      conn
      |> put_req_header("idempotency-key", key)
      |> post(
        ~p"/api/v1/sos-events",
        Map.merge(%{lat: base_lat(), lng: base_lng(), trigger_source: "app_button"}, params)
      )
    end

    test "create with idempotency, owner actions", %{ca: ca} do
      c1 = create(ca, "idem-key-0001")
      body = json_response(c1, 201)
      assert get_resp_header(c1, "idempotent-replayed") == ["false"]
      assert %{"livekit_url" => _, "token" => _, "room" => room} = body["media"]
      assert room == "sos-#{body["sos_event"]["id"]}"
      id = body["sos_event"]["id"]

      c2 = create(ca, "idem-key-0001")
      assert json_response(c2, 201)["sos_event"]["id"] == id
      assert get_resp_header(c2, "idempotent-replayed") == ["true"]

      assert %{"id" => ^id} = ca |> get(~p"/api/v1/sos-events/current") |> json_response(200)
      assert %{"id" => ^id} = ca |> get(~p"/api/v1/sos-events/#{id}") |> json_response(200)

      assert %{"threat" => "medical"} =
               ca
               |> patch(~p"/api/v1/sos-events/#{id}", %{threat: "medical"})
               |> json_response(200)

      assert %{"result" => "throttled"} =
               ca
               |> post(~p"/api/v1/sos-events/#{id}/locations", %{
                 lat: base_lat() + 0.0001,
                 lng: base_lng()
               })
               |> json_response(202)

      assert %{"token" => _} =
               ca |> post(~p"/api/v1/sos-events/#{id}/media-token") |> json_response(200)

      assert %{"status" => "resolved"} =
               ca |> post(~p"/api/v1/sos-events/#{id}/resolve") |> json_response(200)

      ca |> get(~p"/api/v1/sos-events/current") |> problem(404)

      assert [%{"id" => ^id}] =
               ca |> get(~p"/api/v1/me/sos-events") |> json_response(200) |> Map.fetch!("data")
    end

    test "Idempotency-Key is required", %{ca: ca} do
      ca |> post(~p"/api/v1/sos-events", %{}) |> problem(422)
      create(ca, "short") |> problem(422)
    end

    test "401 without token", %{conn: conn} do
      create(conn, "idem-key-0002") |> problem(401)
    end

    test "5 per hour rate limit; replays don't count", %{ca: ca} do
      for i <- 1..5, do: create(ca, "idem-rl-000#{i}") |> json_response(201)
      assert create(ca, "idem-rl-0005") |> json_response(201)
      create(ca, "idem-rl-0006") |> problem(429, "rate_limited")
    end

    test "strangers can't see or act on someone's SOS; alerted contacts can view", %{
      a: a,
      b: b,
      ca: ca,
      cb: cb
    } do
      id =
        create(ca, "idem-key-0003", %{countdown_s: 0})
        |> json_response(201)
        |> get_in(["sos_event", "id"])

      cb |> get(~p"/api/v1/sos-events/#{id}") |> problem(404)
      cb |> post(~p"/api/v1/sos-events/#{id}/media-token") |> problem(404)
      cb |> post(~p"/api/v1/sos-events/#{id}/cancel") |> problem(404)
      cb |> post(~p"/api/v1/sos-events/#{id}/locations", %{lat: 1, lng: 1}) |> problem(404)
      cb |> post(~p"/api/v1/sos-events/#{id}/escalate") |> problem(404)

      contact(a, b)
      {:ok, _} = SosBharat.Safety.Sos.alert_contacts(id)
      assert %{"id" => ^id} = cb |> get(~p"/api/v1/sos-events/#{id}") |> json_response(200)
      # A contact may view and escalate but not cancel or move the location.
      cb |> post(~p"/api/v1/sos-events/#{id}/cancel") |> problem(403)
      cb |> post(~p"/api/v1/sos-events/#{id}/locations", %{lat: 1, lng: 1}) |> problem(403)

      assert %{"level" => _} =
               cb |> post(~p"/api/v1/sos-events/#{id}/escalate") |> json_response(200)

      [alert] = cb |> get(~p"/api/v1/me/sos-alerts") |> json_response(200) |> Map.fetch!("data")

      assert %{"count" => 1} =
               cb |> get(~p"/api/v1/me/sos-alerts/unread-count") |> json_response(200)

      # One alert by id, only for the person who got it.
      assert %{"status" => "sent", "sos_event" => %{"id" => ^id}} =
               cb |> get(~p"/api/v1/sos-alerts/#{alert["id"]}") |> json_response(200)

      ca |> get(~p"/api/v1/sos-alerts/#{alert["id"]}") |> problem(404)
      cb |> get(~p"/api/v1/sos-alerts/abc") |> problem(404)

      ca |> post(~p"/api/v1/sos-alerts/#{alert["id"]}/accept") |> problem(404)
      assert cb |> post(~p"/api/v1/sos-alerts/#{alert["id"]}/seen") |> json_response(200)
      accepted = cb |> post(~p"/api/v1/sos-alerts/#{alert["id"]}/accept") |> json_response(200)
      assert accepted["media"]["token"]

      assert cb
             |> patch(~p"/api/v1/sos-alerts/#{alert["id"]}/responder", %{
               status: "en_route",
               lat: base_lat(),
               lng: base_lng()
             })
             |> json_response(200)

      cb
      |> patch(~p"/api/v1/sos-alerts/#{alert["id"]}/responder", %{status: "flying"})
      |> problem(422)

      # Open now; once the SOS ends it moves to the past ones.
      ids = fn status ->
        cb
        |> get(~p"/api/v1/me/sos-alerts?#{[status: status]}")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])
      end

      assert {ids.("open"), ids.("past")} == {[alert["id"]], []}
      assert ca |> post(~p"/api/v1/sos-events/#{id}/cancel") |> json_response(200)
      assert {ids.("open"), ids.("past")} == {[], [alert["id"]]}
    end
  end
end
