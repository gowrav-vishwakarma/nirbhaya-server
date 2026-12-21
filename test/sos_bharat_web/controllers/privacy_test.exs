defmodule SosBharatWeb.PrivacyTest do
  @moduledoc "§6: SOS IDs instead of phone numbers, user cards, and every allowed phone exposure."
  use SosBharatWeb.ConnCase, async: false
  import Ecto.Query

  alias SosBharat.Accounts.SosId
  alias SosBharat.Repo
  alias SosBharat.Safety.{EmergencyContact, Responder, SosAlert}

  # A whole run of digits that looks like an Indian mobile number (not part of a decimal).
  @phone_pattern ~r/(?<![\d.])(\+?91)?[6-9]\d{9}(?!\d)/

  setup %{conn: conn} do
    a = user(name: "Asha Sharma")
    b = user(name: "Ravi Kumar Meena")
    %{conn: conn, a: a, b: b, ca: auth(conn, a), cb: auth(conn, b)}
  end

  defp digits(phone), do: String.slice(phone, -10, 10)

  describe "SOS ID" do
    test "normalising, display form and lookups in any case or grouping", %{a: a} do
      assert SosId.normalize(" sb-7kq4-m2 ") == "SB7KQ4M2"
      assert SosId.candidates("sb-7kq4-m2") == ["7KQ4M2", "SB7KQ4M2"]
      assert SosId.format("7KQ4M2") == "SB-7KQ4-M2"
      assert SosId.random() =~ ~r/^[2-9A-HJKMNP-Z]{6}$/

      for input <- [
            a.sos_id,
            String.downcase(a.sos_id),
            SosId.format(a.sos_id),
            " " <> String.downcase(SosId.format(a.sos_id))
          ] do
        assert SosId.lookup(input).id == a.id
      end

      assert SosId.lookup("nope") == nil
    end

    test "my SOS ID, rotation once per 30 days", %{a: a, ca: ca} do
      me = ca |> get(~p"/api/v1/me") |> json_response(200)
      assert me["sos_id"] == SosId.format(a.sos_id)
      refute Map.has_key?(me, "referral_code")

      new = ca |> post(~p"/api/v1/me/sos-id/rotate") |> json_response(200)
      assert new["sos_id"] != me["sos_id"]
      assert SosId.lookup(a.sos_id) == nil
      assert SosId.lookup(new["sos_id"]).id == a.id
      ca |> post(~p"/api/v1/me/sos-id/rotate") |> problem(429, "sos_id_rotate_limit")
    end

    test "GET /users/by-sos-id/{code}: card only, rate limited", %{a: a, cb: cb, conn: conn} do
      card =
        cb
        |> get(~p"/api/v1/users/by-sos-id/#{String.downcase(SosId.format(a.sos_id))}")
        |> json_response(200)

      assert card["id"] == a.id and card["first_name"] == "Asha" and
               card["display_name"] == "Asha S."

      assert card["is_verified_neighbour"] == false
      refute card["phone"]
      cb |> get(~p"/api/v1/users/by-sos-id/ZZZZZZ") |> problem(404, "sos_id_not_found")
      conn |> get(~p"/api/v1/users/by-sos-id/#{a.sos_id}") |> problem(401)

      limits = Application.fetch_env!(:sos_bharat, :rate_limits)

      Application.put_env(
        :sos_bharat,
        :rate_limits,
        Keyword.put(limits, :sos_id_lookup, {1, :timer.hours(24)})
      )

      on_exit(fn -> Application.put_env(:sos_bharat, :rate_limits, limits) end)
      c = auth(conn, user())
      c |> get(~p"/api/v1/users/by-sos-id/#{a.sos_id}") |> json_response(200)
      c |> get(~p"/api/v1/users/by-sos-id/#{a.sos_id}") |> problem(429)
    end

    test "display names: first name + initial unless the user opts in", %{b: b, ca: ca, cb: cb} do
      assert %{"display_name" => "Ravi M."} =
               ca |> get(~p"/api/v1/users/#{b.id}") |> json_response(200)

      cb |> patch(~p"/api/v1/me/settings", %{show_full_name: true}) |> json_response(200)

      assert %{"display_name" => "Ravi Kumar Meena"} =
               ca |> get(~p"/api/v1/users/#{b.id}") |> json_response(200)
    end
  end

  describe "contacts by SOS ID" do
    test "add by SOS ID: no phones either way unless shared", %{a: a, b: b, ca: ca, cb: cb} do
      ca |> post(~p"/api/v1/me/contacts", %{}) |> problem(422)

      ca
      |> post(~p"/api/v1/me/contacts", %{sos_id: b.sos_id, phone: b.phone, name: "x"})
      |> problem(422)

      ca |> post(~p"/api/v1/me/contacts", %{sos_id: "ZZZZZZ"}) |> problem(404, "sos_id_not_found")
      ca |> post(~p"/api/v1/me/contacts", %{sos_id: a.sos_id}) |> problem(422, "own_sos_id")

      c =
        ca
        |> post(~p"/api/v1/me/contacts", %{sos_id: SosId.format(b.sos_id)})
        |> json_response(201)

      assert c["added_via"] == "sos_id" and c["status"] == "pending"
      assert c["phone"] == nil
      assert c["name"] == "Ravi M."
      assert c["contact_user"]["sos_id"] == SosId.format(b.sos_id)
      # Stored for SMS alerts, never shown.
      assert Repo.get!(EmergencyContact, c["id"]).phone == b.phone

      [req] =
        cb |> get(~p"/api/v1/me/contact-requests") |> json_response(200) |> Map.fetch!("data")

      assert req["from"]["name"] == "Asha Sharma" and
               req["from"]["sos_id"] == SosId.format(a.sos_id)

      refute inspect(req) =~ digits(a.phone)

      # The push and channel payload carry no phone either.
      [job] = all_enqueued(worker: SosBharat.Notifications.Workers.PushWorker)
      refute inspect(job.args) =~ digits(a.phone)

      # Allowed: B shares the phone with contacts.
      cb
      |> patch(~p"/api/v1/me/settings", %{share_phone_with_contacts: true})
      |> json_response(200)

      assert [%{"phone" => phone}] =
               ca |> get(~p"/api/v1/me/contacts") |> json_response(200) |> Map.fetch!("data")

      assert phone == b.phone
    end

    test "allowed: a contact I added by phone shows the phone I typed", %{ca: ca} do
      c =
        ca
        |> post(~p"/api/v1/me/contacts", %{name: "Mom", phone: "9811122233"})
        |> json_response(201)

      assert c["phone"] == "+919811122233" and c["added_via"] == "phone"
    end
  end

  describe "allowed phone exposures" do
    test "my own phone in /me", %{a: a, ca: ca} do
      assert %{"phone" => phone} = ca |> get(~p"/api/v1/me") |> json_response(200)
      assert phone == a.phone
    end

    test "SOS details: owner and sharing contacts only", %{a: a, b: b, ca: ca, cb: cb, conn: conn} do
      e = sos_event(a)

      Repo.insert!(%EmergencyContact{
        user_id: a.id,
        contact_user_id: b.id,
        name: "B",
        phone: b.phone,
        status: "accepted",
        added_via: "sos_id"
      })

      Repo.insert!(%SosAlert{sos_event_id: e.id, recipient_id: b.id, kind: "contact"})
      v = user(name: "Volunteer Vee")
      Repo.insert!(%SosAlert{sos_event_id: e.id, recipient_id: v.id, kind: "volunteer"})
      cv = auth(conn, v)

      assert %{"owner" => %{"phone" => phone}} =
               ca |> get(~p"/api/v1/sos-events/#{e.id}") |> json_response(200)

      assert phone == a.phone

      contact_view = cb |> get(~p"/api/v1/sos-events/#{e.id}") |> json_response(200)

      assert contact_view["owner"]["phone"] == nil and
               contact_view["owner"]["name"] == "Asha Sharma"

      vol_view = cv |> get(~p"/api/v1/sos-events/#{e.id}") |> json_response(200)
      assert vol_view["owner"]["phone"] == nil and vol_view["owner"]["name"] == "Asha"

      ca
      |> patch(~p"/api/v1/me/settings", %{share_phone_with_contacts: true})
      |> json_response(200)

      assert %{"owner" => %{"phone" => ^phone}} =
               cb |> get(~p"/api/v1/sos-events/#{e.id}") |> json_response(200)

      assert %{"owner" => %{"phone" => nil}} =
               cv |> get(~p"/api/v1/sos-events/#{e.id}") |> json_response(200)
    end

    test "shop phone only when phone_public", %{a: a, ca: ca, conn: conn} do
      s =
        ca
        |> put(~p"/api/v1/me/shop", %{
          name: "Chai",
          category: "beverages",
          lat: base_lat(),
          lng: base_lng()
        })
        |> json_response(200)

      assert conn
             |> get(~p"/api/v1/shops/#{s["id"]}")
             |> json_response(200)
             |> get_in(["shop", "phone"]) == nil

      ca |> put(~p"/api/v1/me/shop", %{phone_public: true}) |> json_response(200)

      assert conn
             |> get(~p"/api/v1/shops/#{s["id"]}")
             |> json_response(200)
             |> get_in(["shop", "phone"]) == a.phone
    end

    test "admins see phones and each view is audited", %{a: a, conn: conn} do
      admin = admin_auth(conn, admin(["users.read", "sos.read"]))

      assert %{"user" => %{"phone" => phone}} =
               admin |> get(~p"/api/v1/admin/users/#{a.id}") |> json_response(200)

      assert phone == a.phone
      assert Repo.get_by(SosBharat.AuditLog, action: "phone.viewed", target_id: a.id)

      admin |> get(~p"/api/v1/admin/users") |> json_response(200)
      e = sos_event(a)
      admin |> get(~p"/api/v1/admin/sos-events/#{e.id}") |> json_response(200)

      assert Repo.aggregate(
               from(l in SosBharat.AuditLog, where: l.action == "phone.viewed"),
               :count
             ) == 3
    end
  end

  test "sweep: no phone number appears in what other users see", %{
    a: a,
    b: b,
    ca: ca,
    cb: cb,
    conn: conn
  } do
    # A: a post, a comment, a like, a shop, an SOS that B was alerted to and responded to.
    p =
      ca
      |> post(~p"/api/v1/posts", %{
        title: "Hello",
        body: "World",
        lat: base_lat(),
        lng: base_lng()
      })
      |> json_response(201)

    ca |> post(~p"/api/v1/posts/#{p["id"]}/comments", %{body: "First"}) |> json_response(201)
    ca |> put(~p"/api/v1/posts/#{p["id"]}/like") |> json_response(200)
    cb |> put(~p"/api/v1/posts/#{p["id"]}/like") |> json_response(200)
    place(a)
    place(b, 0.002, 0.0)

    shop =
      ca
      |> put(~p"/api/v1/me/shop", %{
        name: "Chai",
        category: "beverages",
        whatsapp: nil,
        lat: base_lat(),
        lng: base_lng()
      })
      |> json_response(200)

    ca |> post(~p"/api/v1/me/contacts", %{sos_id: b.sos_id}) |> json_response(201)

    e = sos_event(a)
    alert = Repo.insert!(%SosAlert{sos_event_id: e.id, recipient_id: b.id, kind: "volunteer"})
    Repo.insert!(%Responder{sos_event_id: e.id, user_id: b.id, accepted_at: DateTime.utc_now()})

    seen_by_b = [
      cb |> get(~p"/api/v1/posts/feed"),
      cb |> get(~p"/api/v1/posts/#{p["id"]}"),
      cb |> get(~p"/api/v1/posts/#{p["id"]}/comments"),
      cb |> get(~p"/api/v1/posts/#{p["id"]}/likes"),
      cb |> get(~p"/api/v1/users/#{a.id}"),
      cb |> get(~p"/api/v1/users/#{a.id}/posts"),
      cb |> get(~p"/api/v1/users/by-sos-id/#{a.sos_id}"),
      cb |> get(~p"/api/v1/leaderboard"),
      cb |> get(~p"/api/v1/shops/nearby", %{lat: base_lat(), lng: base_lng()}),
      cb |> get(~p"/api/v1/shops/#{shop["id"]}"),
      cb |> get(~p"/api/v1/me/contact-requests"),
      cb |> get(~p"/api/v1/me/sos-alerts"),
      cb |> get(~p"/api/v1/sos-events/#{e.id}"),
      cb |> post(~p"/api/v1/sos-alerts/#{alert.id}/seen"),
      cb |> get(~p"/api/v1/volunteers/nearby", %{lat: base_lat(), lng: base_lng()}),
      conn |> get(~p"/api/v1/posts/#{p["id"]}")
    ]

    e
    |> Ecto.Changeset.change(status: "resolved", resolved_at: DateTime.utc_now())
    |> Repo.update!()

    seen_by_a = [
      ca |> get(~p"/api/v1/sos-events/#{e.id}/feedback-targets"),
      ca |> get(~p"/api/v1/posts/#{p["id"]}/likes"),
      ca |> get(~p"/api/v1/me/contacts"),
      ca |> get(~p"/api/v1/users/#{b.id}")
    ]

    for {resp, other} <- Enum.map(seen_by_b, &{&1, a}) ++ Enum.map(seen_by_a, &{&1, b}) do
      assert resp.status in 200..299, "#{resp.request_path} → #{resp.status}: #{resp.resp_body}"

      refute resp.resp_body =~ digits(other.phone),
             "#{resp.request_path} leaks a phone: #{resp.resp_body}"

      refute resp.resp_body =~ @phone_pattern,
             "#{resp.request_path} has a phone-like number: #{resp.resp_body}"
    end
  end
end
