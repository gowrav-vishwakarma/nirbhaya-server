defmodule SosBharat.Safety.SosLifecycleTest do
  use SosBharat.DataCase, async: false

  alias SosBharat.Safety.{Sos, SosAlert, SosEvent, SosLocation}
  alias SosBharat.Safety.Workers.{SosAlertContacts, SosAutoResolve, SosCloseRoom, SosEscalate}

  @geo %{"lat" => 26.9124, "lng" => 75.7873}

  setup do
    owner = user(name: "Asha", is_volunteer: false)
    friend = user(name: "Friend")
    contact(owner, friend)
    # Volunteers: one ~550 m away (inside 1 km), one ~2.2 km away (inside 3 km), one 10 km away.
    near = user(is_volunteer: true)
    place(near, 0.005, 0.0)
    wider = user(is_volunteer: true)
    place(wider, 0.02, 0.0)
    far = user(is_volunteer: true)
    place(far, 0.09, 0.0)
    %{owner: owner, friend: friend, near: near, wider: wider, far: far}
  end

  defp recipients(event_id),
    do:
      Repo.all(
        from a in SosAlert, where: a.sos_event_id == ^event_id, select: {a.recipient_id, a.kind}
      )
      |> MapSet.new()

  test "full escalation: countdown → contacts → nearby → wider radius", ctx do
    assert {:ok, e, :created} =
             Sos.create(
               ctx.owner,
               Map.merge(@geo, %{"countdown_s" => 10, "contacts_only" => false}),
               "key-00000001"
             )

    assert e.status == "countdown"
    assert e.media_room == "sos-#{e.id}"
    assert Repo.aggregate(from(l in SosLocation, where: l.sos_event_id == ^e.id), :count) == 1
    assert_enqueued(worker: SosAlertContacts, args: %{"sos_event_id" => e.id})

    # Step 2 runs at alert_at.
    expect(SosBharat.PushMock, :send, 1, fn _token, msg ->
      assert msg.sos == :siren
      :ok
    end)

    device(ctx.friend, push_token: "friend-token")
    assert :ok = perform_job(SosAlertContacts, %{"sos_event_id" => e.id})
    assert_enqueued(worker: SosBharat.Notifications.Workers.PushWorker)
    Oban.drain_queue(queue: :push)

    e = Repo.get!(SosEvent, e.id)
    assert e.status == "active"
    # Not contacts-only: nearby volunteers alerted immediately (level 2), level 3 scheduled.
    assert e.escalation_level == 2

    assert recipients(e.id) ==
             MapSet.new([{ctx.friend.id, "contact"}, {ctx.near.id, "volunteer"}])

    assert_enqueued(worker: SosEscalate, args: %{"sos_event_id" => e.id, "level" => 3})

    # Step 3: wider radius (3 × 1 km) after the delay.
    assert :ok = perform_job(SosEscalate, %{"sos_event_id" => e.id, "level" => 3})
    assert recipients(e.id) |> MapSet.member?({ctx.wider.id, "volunteer"})
    refute recipients(e.id) |> Enum.any?(fn {id, _} -> id == ctx.far.id end)
    assert Repo.get!(SosEvent, e.id).escalation_level == 3

    # Running the job again does nothing (idempotent).
    n = MapSet.size(recipients(e.id))
    perform_job(SosAlertContacts, %{"sos_event_id" => e.id})
    assert MapSet.size(recipients(e.id)) == n
  end

  test "the siren is for helpers only, never for someone in danger", ctx do
    sounds = fn user ->
      all_enqueued(
        worker: SosBharat.Notifications.Workers.PushWorker,
        args: %{"user_id" => user.id}
      )
      |> Enum.map(& &1.args["sos"])
      |> Enum.uniq()
    end

    # The nearby volunteer has an SOS of their own open.
    {:ok, _, :created} =
      Sos.create(ctx.near, Map.merge(@geo, %{"contacts_only" => true}), "key-siren-01")

    {:ok, e, :created} =
      Sos.create(ctx.owner, Map.merge(@geo, %{"contacts_only" => false}), "key-siren-02")

    {:ok, _} = Sos.alert_contacts(e.id)
    assert sounds.(ctx.friend) == ["siren"]
    assert sounds.(ctx.near) == ["quiet"]

    alert = Repo.get_by!(SosAlert, sos_event_id: e.id, recipient_id: ctx.friend.id)
    {:ok, _} = Sos.accept(alert, ctx.friend)
    {:ok, _} = Sos.update_responder(Repo.reload!(alert), ctx.friend, %{"status" => "arrived"})
    assert sounds.(ctx.owner) == ["quiet"]
  end

  test "contacts-only SOS waits before volunteers and stops once someone accepts", ctx do
    {:ok, e, _} =
      Sos.create(
        ctx.owner,
        Map.merge(@geo, %{"countdown_s" => 0, "contacts_only" => true}),
        "key-00000002"
      )

    {:ok, e} = Sos.alert_contacts(e.id)
    assert e.escalation_level == 1
    assert recipients(e.id) == MapSet.new([{ctx.friend.id, "contact"}])
    assert_enqueued(worker: SosEscalate, args: %{"sos_event_id" => e.id, "level" => 2})

    alert = Repo.get_by!(SosAlert, sos_event_id: e.id, recipient_id: ctx.friend.id)
    assert {:ok, %{media: media}} = Sos.accept(alert, ctx.friend)
    assert media.room == "sos-#{e.id}"
    assert :ok = perform_job(SosEscalate, %{"sos_event_id" => e.id, "level" => 2})
    assert MapSet.size(recipients(e.id)) == 1
  end

  test "no location: escalation snoozes", ctx do
    {:ok, e, _} = Sos.create(ctx.owner, %{"countdown_s" => 0}, "key-00000003")
    {:ok, _} = Sos.alert_contacts(e.id)
    assert {:snooze, 20} = perform_job(SosEscalate, %{"sos_event_id" => e.id, "level" => 2})

    assert {:error, {:unprocessable, "location_pending", _}} =
             Sos.escalate_now(Repo.get!(SosEvent, e.id), ctx.owner)
  end

  test "idempotency key replays and a new SOS supersedes the open one", ctx do
    {:ok, e1, :created} = Sos.create(ctx.owner, @geo, "key-00000004")
    assert {:ok, ^e1, :replayed} = Sos.create(ctx.owner, @geo, "key-00000004")
    {:ok, e2, :created} = Sos.create(ctx.owner, @geo, "key-00000005")
    assert Repo.get!(SosEvent, e1.id).status == "cancelled"
    assert Sos.current(ctx.owner).id == e2.id
  end

  test "validation errors", ctx do
    assert {:error, {:validation, %{countdown_s: _}}} =
             Sos.create(ctx.owner, %{"countdown_s" => 999}, "key-00000006")

    assert {:error, {:validation, %{lat: _}}} =
             Sos.create(ctx.owner, %{"lat" => 200, "lng" => 0}, "key-00000007")

    assert {:error, {:validation, %{trigger_device_id: _}}} =
             Sos.create(ctx.owner, %{"trigger_device_id" => 999_999}, "key-00000008")
  end

  test "locations are throttled and closed events refuse them", ctx do
    {:ok, e, _} = Sos.create(ctx.owner, %{"countdown_s" => 0}, "key-00000009")
    assert {:ok, :stored} = Sos.record_location(e, @geo)
    assert {:ok, :throttled} = Sos.record_location(e, @geo)
    assert {:error, {:validation, _}} = Sos.record_location(e, %{})
    {:ok, e} = Sos.resolve(Repo.get!(SosEvent, e.id))
    assert e.status == "resolved"
    assert_enqueued(worker: SosCloseRoom)
    assert {:error, {:conflict, "sos_closed", _}} = Sos.record_location(e, @geo)
    assert {:error, {:conflict, "sos_closed", _}} = Sos.media_token(e, ctx.owner)
  end

  test "cancel closes open alerts", ctx do
    {:ok, e, _} = Sos.create(ctx.owner, Map.put(@geo, "countdown_s", 0), "key-00000010")
    {:ok, _} = Sos.alert_contacts(e.id)
    {:ok, e} = Sos.cancel(Repo.get!(SosEvent, e.id))
    assert e.status == "cancelled"
    statuses = Repo.all(from a in SosAlert, where: a.sos_event_id == ^e.id, select: a.status)
    refute Enum.any?(statuses, &(&1 in ["sent", "seen"]))
  end

  test "media tokens: owner publishes, accepted contact views, stranger is refused", ctx do
    {:ok, e, _} = Sos.create(ctx.owner, Map.put(@geo, "countdown_s", 0), "key-00000011")
    {:ok, _} = Sos.alert_contacts(e.id)
    e = Repo.get!(SosEvent, e.id)

    {:ok, %{token: t}} = Sos.media_token(e, ctx.owner)
    assert claims(t)["video"]["canPublish"] == true
    assert claims(t)["video"]["room"] == "sos-#{e.id}"
    assert claims(t)["exp"] - claims(t)["nbf"] <= 2 * 3600 + 60

    {:ok, %{token: t2}} = Sos.media_token(e, ctx.friend)
    assert claims(t2)["video"]["canSubscribe"] == true
    assert claims(t2)["video"]["canPublishSources"] == ["microphone"]

    stranger = user()
    assert {:error, _} = Sos.media_token(e, stranger)
  end

  test "feedback after resolve awards helpers", ctx do
    point_rule("sos_helped", 7, "always")
    {:ok, e, _} = Sos.create(ctx.owner, Map.put(@geo, "countdown_s", 0), "key-00000012")
    {:ok, _} = Sos.alert_contacts(e.id)
    alert = Repo.get_by!(SosAlert, sos_event_id: e.id, recipient_id: ctx.friend.id)
    {:ok, _} = Sos.accept(alert, ctx.friend)
    e = Repo.get!(SosEvent, e.id)
    assert {:error, {:conflict, "sos_not_resolved", _}} = Sos.feedback_targets(e)
    {:ok, e} = Sos.resolve(e)
    {:ok, [target]} = Sos.feedback_targets(e)
    assert target.user_id == ctx.friend.id

    {:ok, [_]} =
      Sos.give_feedback(e, ctx.owner, [
        %{"receiver_id" => ctx.friend.id, "rating" => 5, "text" => "thanks"}
      ])

    assert Repo.reload(ctx.friend).points >= 7
  end

  test "auto-resolve stale events and purge old locations", ctx do
    {:ok, e, _} = Sos.create(ctx.owner, Map.put(@geo, "countdown_s", 0), "key-00000013")
    later = DateTime.add(DateTime.utc_now(), 25 * 3600)
    assert 1 = Sos.auto_resolve_stale(later)
    assert Repo.get!(SosEvent, e.id).status == "resolved"
    assert :ok = perform_job(SosAutoResolve, %{})

    assert {:ok, n} = Sos.purge_old_locations(DateTime.add(later, 91 * 86_400))
    assert n >= 1
    assert Repo.aggregate(from(l in SosLocation, where: l.sos_event_id == ^e.id), :count) == 0
    assert Repo.get!(SosEvent, e.id).geo == nil
  end

  defp claims(jwt) do
    [_, p, _] = String.split(jwt, ".")
    p |> Base.url_decode64!(padding: false) |> Jason.decode!()
  end
end
