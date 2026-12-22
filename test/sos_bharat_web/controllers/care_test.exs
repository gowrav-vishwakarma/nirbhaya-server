defmodule SosBharatWeb.CareTest do
  @moduledoc "§9.4 daily check-in and §9.5 safe trip."
  use SosBharatWeb.ConnCase, async: false
  import Ecto.Query

  alias SosBharat.Care.{Checkin, Checkins, Trip, Trips}
  alias SosBharat.Notifications.Workers.PushWorker
  alias SosBharat.Repo

  # 2027-01-05 is a Tuesday. IST = UTC + 5:30, so 07:00 IST = 01:30 UTC.
  @day ~D[2027-01-05]
  defp ist(h, m),
    do:
      DateTime.new!(@day, Time.new!(h, m, 0), "Etc/UTC")
      |> DateTime.add(-19_800)
      |> Map.put(:microsecond, {0, 6})

  defp pushes do
    all_enqueued(worker: PushWorker) |> Enum.map(& &1.args)
  end

  defp pushes_to(uid), do: Enum.filter(pushes(), &(&1["user_id"] == uid))

  defp clear_pushes, do: Repo.delete_all(Oban.Job)

  setup %{conn: conn} do
    parent = user(name: "Kamla Devi")
    child = user(name: "Sunita Devi")
    c = contact(parent, child, %{can_raise_sos: true, relationship: "daughter"})

    %{
      conn: conn,
      parent: parent,
      child: child,
      contact: c,
      cp: auth(conn, parent),
      cc: auth(conn, child)
    }
  end

  defp schedule!(cp, c, extra \\ %{}) do
    cp
    |> put(
      ~p"/api/v1/me/checkin",
      Map.merge(
        %{window_start: "07:00", deadline: "10:00", notify_contact_ids: [c.id]},
        extra
      )
    )
    |> json_response(200)
  end

  describe "check-in schedule" do
    test "set up, read back, validated", %{cp: cp, contact: c, cc: cc} do
      body = schedule!(cp, c, %{share_last_location: true})
      assert body["schedule"]["window_start"] == "07:00"
      assert body["schedule"]["deadline"] == "10:00"
      assert body["schedule"]["days"] == [1, 2, 3, 4, 5, 6, 7]

      assert get(cp, ~p"/api/v1/me/checkin")
             |> json_response(200)
             |> get_in(["schedule", "notify_contact_ids"]) ==
               [c.id]

      # deadline too close to the start
      put(cp, ~p"/api/v1/me/checkin", %{
        window_start: "07:00",
        deadline: "07:10",
        notify_contact_ids: [c.id]
      })
      |> problem(422)

      # nobody to alert
      put(cp, ~p"/api/v1/me/checkin", %{
        window_start: "07:00",
        deadline: "10:00",
        notify_contact_ids: []
      })
      |> problem(422)

      # someone else's contact id
      other = user()
      oc = contact(other, user())

      put(cp, ~p"/api/v1/me/checkin", %{
        window_start: "07:00",
        deadline: "10:00",
        notify_contact_ids: [oc.id]
      })
      |> problem(422)

      # the child has no schedule
      assert get(cc, ~p"/api/v1/me/checkin") |> json_response(200) |> Map.get("schedule") == nil
    end

    test "no server reminders; one alert at the deadline; then a late OK", %{
      cp: cp,
      contact: c,
      parent: parent,
      child: child,
      cc: cc
    } do
      schedule!(cp, c)
      clear_pushes()

      # inside the window nobody gets a push: the parent's app reminds locally
      for {h, m} <- [{6, 59}, {7, 0}, {9, 30}, {9, 59}], do: Checkins.tick(ist(h, m))
      assert pushes() == []
      assert Repo.all(Checkin) == []

      # deadline: the child is alerted, once; the day is missed
      clear_pushes()
      Checkins.tick(ist(10, 0))
      Checkins.tick(ist(10, 1))
      assert [%{"title" => title, "data" => %{"type" => "checkin_missed"}}] = pushes_to(child.id)
      assert title =~ "Kamla"
      assert Repo.get_by!(Checkin, user_id: parent.id, day: @day).status == "missed"

      # the child sees it on trusted-by (status for "today" uses that day)
      assert %{status: "missed"} =
               Checkins.status_for_viewer(child.id, [parent.id], ist(10, 5))[parent.id]

      # a late OK tells the child
      clear_pushes()
      {:ok, k} = Checkins.ok(parent, ist(10, 20))
      assert k.status == "ok"
      assert [%{"data" => %{"type" => "checkin_ok"}}] = pushes_to(child.id)

      # trusted-by today (real clock) shows the schedule
      [row] = get(cc, ~p"/api/v1/me/trusted-by") |> json_response(200) |> Map.get("data")
      assert row["checkin"]["window_start"] == "07:00"
    end

    test "an OK before the deadline stops the alert", %{
      cp: cp,
      contact: c,
      parent: parent,
      child: child
    } do
      schedule!(cp, c)
      Checkins.tick(ist(7, 0))
      {:ok, _} = Checkins.ok(parent, ist(8, 0))
      clear_pushes()

      Checkins.tick(ist(9, 30))
      Checkins.tick(ist(10, 0))
      assert pushes() == []
      assert Repo.get_by!(Checkin, user_id: parent.id, day: @day).status == "ok"
      _ = child
    end

    test "paused and off days are skipped", %{cp: cp, contact: c, parent: parent, child: child} do
      # Tuesday is day 2: only Mondays
      schedule!(cp, c, %{days: [1]})
      clear_pushes()
      Checkins.tick(ist(10, 0))
      assert pushes() == []

      schedule!(cp, c, %{days: [2], paused_until: "2027-01-06"})
      Checkins.tick(ist(10, 0))
      assert pushes() == []

      assert %{status: "paused"} =
               Checkins.status_for_viewer(child.id, [parent.id], ist(10, 5))[parent.id]
    end

    test "an open family app hears when it is turned on, paused, or no longer theirs", %{
      cp: cp,
      contact: c,
      parent: parent,
      child: child
    } do
      SosBharatWeb.Endpoint.subscribe("user:#{child.id}")
      schedule!(cp, c)
      assert_receive %Phoenix.Socket.Broadcast{event: "care_update"}
      schedule!(cp, c, %{paused_until: "2027-01-06"})
      assert_receive %Phoenix.Socket.Broadcast{event: "care_update"}
      schedule!(cp, contact(parent, user()))
      assert_receive %Phoenix.Socket.Broadcast{event: "care_update"}
    end

    test "\"include my last location\" alone lets the app store it, and the alert carries it", %{
      cp: cp,
      contact: c,
      parent: parent,
      child: child
    } do
      here = %{lat: base_lat(), lng: base_lng()}
      schedule!(cp, c)
      put(cp, ~p"/api/v1/me/last-location", here) |> problem(422, "location_sharing_off")

      schedule!(cp, c, %{share_last_location: true})

      assert %{"stored" => true} =
               put(cp, ~p"/api/v1/me/last-location", here) |> json_response(200)

      Repo.update_all(from(u in SosBharat.Accounts.User, where: u.id == ^parent.id),
        set: [last_location_at: ist(9, 0)]
      )

      clear_pushes()
      Checkins.tick(ist(10, 0))
      assert [%{"data" => %{"lat" => lat}}] = pushes_to(child.id)
      assert lat == base_lat()
    end

    test "POST /me/checkin/ok", %{cp: cp} do
      assert %{"status" => "ok"} = post(cp, ~p"/api/v1/me/checkin/ok") |> json_response(200)

      assert [%{"status" => "ok"}] =
               get(cp, ~p"/api/v1/me/checkins") |> json_response(200) |> Map.get("data")
    end
  end

  describe "check-in suggestions" do
    test "a trusted contact suggests; the person accepts", %{
      cp: cp,
      cc: cc,
      parent: parent,
      child: child,
      contact: c
    } do
      SosBharatWeb.Endpoint.subscribe("user:#{parent.id}")

      s =
        cc
        |> post(~p"/api/v1/contacts/#{parent.id}/checkin-suggestion", %{
          window_start: "08:00",
          deadline: "11:00",
          days: [1, 2, 3, 4, 5]
        })
        |> json_response(201)

      assert s["from"]["display_name"] =~ "Sunita"
      # an open app reloads
      assert_receive %Phoenix.Socket.Broadcast{event: "care_update"}

      assert [%{"id" => sid}] =
               get(cp, ~p"/api/v1/me/checkin") |> json_response(200) |> Map.get("suggestions")

      SosBharatWeb.Endpoint.subscribe("user:#{child.id}")
      body = post(cp, ~p"/api/v1/checkin-suggestions/#{sid}/accept") |> json_response(200)
      assert_receive %Phoenix.Socket.Broadcast{event: "care_update"}
      assert body["schedule"]["window_start"] == "08:00"
      assert body["schedule"]["days"] == [1, 2, 3, 4, 5]
      assert body["schedule"]["notify_contact_ids"] == [c.id]

      # already answered
      post(cp, ~p"/api/v1/checkin-suggestions/#{sid}/decline") |> problem(422, "already_decided")
    end

    test "only a trusted contact can suggest, and only the person can answer", %{
      conn: conn,
      cc: cc,
      parent: parent,
      child: child
    } do
      stranger = auth(conn, user())

      stranger
      |> post(~p"/api/v1/contacts/#{parent.id}/checkin-suggestion", %{
        window_start: "08:00",
        deadline: "11:00"
      })
      |> problem(404)

      # the child is the parent's contact, not the other way round
      cpar = auth(conn, parent)

      cpar
      |> post(~p"/api/v1/contacts/#{child.id}/checkin-suggestion", %{
        window_start: "08:00",
        deadline: "11:00"
      })
      |> problem(404)

      s =
        cc
        |> post(~p"/api/v1/contacts/#{parent.id}/checkin-suggestion", %{
          window_start: "08:00",
          deadline: "11:00"
        })
        |> json_response(201)

      post(cc, ~p"/api/v1/checkin-suggestions/#{s["id"]}/accept") |> problem(404)
    end
  end

  # ------------------------------------------------------------------ trips

  defp start_trip(cp, c, extra \\ %{}) do
    at = DateTime.utc_now() |> DateTime.add(1800) |> DateTime.to_iso8601()

    cp
    |> post(
      ~p"/api/v1/trips",
      Map.merge(
        %{
          destination: %{lat: base_lat() + 0.01, lng: base_lng(), label: "Home"},
          expected_arrival_at: at,
          share_with: [c.id],
          lat: base_lat(),
          lng: base_lng()
        },
        extra
      )
    )
  end

  describe "safe trip" do
    test "start, follow, arrive", %{cp: cp, cc: cc, contact: c, child: child, conn: conn} do
      t = start_trip(cp, c) |> json_response(201)
      assert t["destination"]["label"] == "Home"
      assert t["share_with"] == [c.id]
      assert [%{"data" => %{"type" => "trip_started"}}] = pushes_to(child.id)

      # one active trip at a time
      start_trip(cp, c) |> problem(422)

      # the contact follows; a stranger can't
      seen = get(cc, ~p"/api/v1/trips/#{t["id"]}") |> json_response(200)
      assert seen["user"]["display_name"] =~ "Kamla"
      refute Map.has_key?(seen, "share_with")
      get(auth(conn, user()), ~p"/api/v1/trips/#{t["id"]}") |> problem(404)

      # live location reaches the contact's user channel
      SosBharatWeb.Endpoint.subscribe("user:#{child.id}")

      put(cp, ~p"/api/v1/trips/#{t["id"]}/location", %{lat: base_lat() + 0.005, lng: base_lng()})
      |> json_response(200)

      assert_receive %Phoenix.Socket.Broadcast{event: "trip_update", payload: %{status: "active"}}

      assert %{"status" => "arrived"} =
               post(cp, ~p"/api/v1/trips/#{t["id"]}/arrived") |> json_response(200)

      assert Enum.any?(pushes_to(child.id), &(&1["data"]["type"] == "trip_arrived"))

      # ended: the contact can no longer see it; the owner can
      get(cc, ~p"/api/v1/trips/#{t["id"]}") |> problem(404)
      assert get(cp, ~p"/api/v1/trips/current") |> json_response(200) == %{"trip" => nil}
      post(cp, ~p"/api/v1/trips/#{t["id"]}/cancel") |> problem(422, "trip_ended")
    end

    test "contacts find an open trip without the push, and hear of every change", %{
      cp: cp,
      cc: cc,
      contact: c,
      parent: parent,
      child: child,
      conn: conn
    } do
      shared = fn conn ->
        get(conn, ~p"/api/v1/trips/shared") |> json_response(200) |> Map.fetch!("data")
      end

      care_update = fn user ->
        topic = "user:#{user.id}"
        assert_receive %Phoenix.Socket.Broadcast{event: "care_update", topic: ^topic}
      end

      get(conn, ~p"/api/v1/trips/shared") |> problem(401)
      assert shared.(cc) == []
      SosBharatWeb.Endpoint.subscribe("user:#{parent.id}")
      SosBharatWeb.Endpoint.subscribe("user:#{child.id}")

      # started without a location: still announced
      t = start_trip(cp, c, %{lat: nil, lng: nil}) |> json_response(201)
      care_update.(child)
      assert [%{"id" => id, "user" => %{"display_name" => name}}] = shared.(cc)
      assert id == t["id"] and name =~ "Kamla"

      # not for the traveller, a stranger, or a contact it wasn't shared with
      other = user()
      contact(parent, other)
      for u <- [parent, other, user()], do: assert(shared.(auth(conn, u)) == [])

      # asked: the traveller's open app shows it; then both hear of the alert
      late = DateTime.add(Repo.get!(Trip, id).expected_arrival_at, 600)
      Trips.tick(late)
      care_update.(parent)
      refute_received %Phoenix.Socket.Broadcast{event: "care_update"}
      Trips.tick(DateTime.add(late, 120))
      care_update.(parent)
      care_update.(child)
      assert [%{"alerted_at" => at}] = shared.(cc)
      assert at

      post(cp, ~p"/api/v1/trips/#{id}/ok", %{extend_min: 15}) |> json_response(200)
      care_update.(child)

      post(cp, ~p"/api/v1/trips/#{id}/arrived") |> json_response(200)
      care_update.(child)
      assert shared.(cc) == []
    end

    test "validation", %{cp: cp, contact: c} do
      start_trip(cp, c, %{share_with: []}) |> problem(422)
      start_trip(cp, c, %{destination: %{lat: 200, lng: 0}}) |> problem(422)

      start_trip(cp, c, %{
        expected_arrival_at: DateTime.utc_now() |> DateTime.add(-60) |> DateTime.to_iso8601()
      })
      |> problem(422)

      oc = contact(user(), user())
      start_trip(cp, c, %{share_with: [oc.id]}) |> problem(422)
    end

    test "overdue: ask, then alert after 2 min; OK tells the contacts", %{
      cp: cp,
      contact: c,
      parent: parent,
      child: child
    } do
      t = start_trip(cp, c) |> json_response(201)
      trip = Repo.get!(Trip, t["id"])
      clear_pushes()

      # on time, recent location: nothing
      Trips.tick(DateTime.add(trip.inserted_at, 60))
      assert pushes() == []

      # overdue by 10 min: the traveller is asked, once
      late = DateTime.add(trip.expected_arrival_at, 600)
      Trips.tick(late)
      Trips.tick(DateTime.add(late, 30))
      assert [%{"data" => %{"type" => "trip_check"}}] = pushes_to(parent.id)
      assert pushes_to(child.id) == []

      # no answer for 2 min: the contacts are alerted with the last location, once
      Trips.tick(DateTime.add(late, 120))
      Trips.tick(DateTime.add(late, 180))
      assert [%{"data" => %{"type" => "trip_alert"} = data}] = pushes_to(child.id)
      assert data["lat"] == base_lat()

      clear_pushes()

      assert %{"asked_at" => nil, "alerted_at" => nil} =
               post(cp, ~p"/api/v1/trips/#{t["id"]}/ok", %{extend_min: 15}) |> json_response(200)

      assert [%{"data" => %{"type" => "trip_ok"}}] = pushes_to(child.id)

      # silent again after the OK: asked again, and the contacts are alerted again
      clear_pushes()
      later = DateTime.add(Repo.get!(Trip, t["id"]).expected_arrival_at, 600)
      Trips.tick(later)
      Trips.tick(DateTime.add(later, 120))
      assert [%{"data" => %{"type" => "trip_alert"}}] = pushes_to(child.id)
    end

    test "no location for 10 min asks the traveller", %{cp: cp, contact: c, parent: parent} do
      t = start_trip(cp, c) |> json_response(201)
      trip = Repo.get!(Trip, t["id"])
      clear_pushes()
      Trips.tick(DateTime.add(trip.last_location_at, 601))
      assert [%{"data" => %{"type" => "trip_check"}}] = pushes_to(parent.id)
    end

    test "SOS from a trip", %{cp: cp, contact: c} do
      t = start_trip(cp, c) |> json_response(201)
      body = post(cp, ~p"/api/v1/trips/#{t["id"]}/sos") |> json_response(200)
      assert body["trip"]["status"] == "sos"
      e = Repo.get!(SosBharat.Safety.SosEvent, body["sos_event_id"])
      assert e.status == "active"
      assert e.note =~ "Home"
    end

    test "purge deletes ended trips after 7 days, keeps SOS ones", %{cp: cp, contact: c} do
      t1 = start_trip(cp, c) |> json_response(201)
      post(cp, ~p"/api/v1/trips/#{t1["id"]}/arrived") |> json_response(200)
      t2 = start_trip(cp, c) |> json_response(201)
      post(cp, ~p"/api/v1/trips/#{t2["id"]}/sos") |> json_response(200)

      {:ok, 0} = Trips.purge()
      {:ok, 1} = Trips.purge(DateTime.add(DateTime.utc_now(), 8 * 86_400))
      assert Repo.all(from t in Trip, select: t.id) == [t2["id"]]
    end
  end
end
