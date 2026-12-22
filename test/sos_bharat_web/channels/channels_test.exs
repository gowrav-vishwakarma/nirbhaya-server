defmodule SosBharatWeb.ChannelsTest do
  use SosBharatWeb.ChannelCase, async: false

  alias SosBharatWeb.{AdminSocket, UserSocket}

  defp socket_for(user) do
    {:ok, socket} = connect(UserSocket, %{"token" => token(user)})
    socket
  end

  test "socket connect requires a valid, unblocked user token" do
    u = user()
    assert {:ok, s} = connect(UserSocket, %{"token" => token(u)})
    assert s.assigns.user.id == u.id
    assert :error = connect(UserSocket, %{"token" => "junk"})
    assert :error = connect(UserSocket, %{})
    assert :error = connect(UserSocket, %{"token" => admin_token(admin())})
    blocked = user(status: "blocked")
    assert :error = connect(UserSocket, %{"token" => token(blocked)})
  end

  test "user channel: only your own topic" do
    a = user()
    b = user()
    assert {:ok, _, _} = subscribe_and_join(socket_for(a), "user:#{a.id}", %{})

    assert {:error, %{reason: "forbidden"}} =
             subscribe_and_join(socket_for(a), "user:#{b.id}", %{})

    assert {:error, %{reason: "forbidden"}} = subscribe_and_join(socket_for(a), "user:abc", %{})

    SosBharat.Notifications.broadcast(a.id, "notification", %{title: "hi"})
    assert_push "notification", %{title: "hi"}
  end

  test "sos channel: owner and alerted contact join, stranger refused; owner pushes location" do
    owner = user()
    friend = user()
    stranger = user()
    contact(owner, friend)
    e = sos_event(owner)
    {:ok, _} = SosBharat.Safety.Sos.alert_contacts(e.id) |> then(fn _ -> {:ok, nil} end)

    assert {:ok, reply, os} = subscribe_and_join(socket_for(owner), "sos:#{e.id}", %{})
    assert reply.status == "active"

    assert {:error, %{reason: "forbidden"}} =
             subscribe_and_join(socket_for(stranger), "sos:#{e.id}", %{})

    assert {:error, %{reason: "forbidden"}} =
             subscribe_and_join(socket_for(owner), "sos:999999999", %{})

    assert {:ok, _, fs} = subscribe_and_join(socket_for(friend), "sos:#{e.id}", %{})

    ref = push(os, "location", %{"lat" => 26.95, "lng" => 75.79, "accuracy_m" => 5})
    assert_reply ref, :ok, %{result: _}

    # A contact can't move the victim's location.
    ref = push(fs, "location", %{"lat" => 1.0, "lng" => 1.0})
    assert_reply ref, :error, %{reason: "forbidden"}

    ref = push(fs, "responder_location", %{"lat" => 26.9, "lng" => 75.7})
    assert_reply ref, :error, %{reason: _}
  end

  test "call channel: only caller and callee; signalling relayed" do
    a = user()
    b = user()
    contact(a, b)
    {:ok, call} = SosBharat.Media.create_call(a, %{"callee_id" => b.id})
    assert {:ok, _, sa} = subscribe_and_join(socket_for(a), "call:#{call.id}", %{})
    assert {:error, _} = subscribe_and_join(socket_for(user()), "call:#{call.id}", %{})
    {:ok, _, _sb} = subscribe_and_join(socket_for(b), "call:#{call.id}", %{})
    ref = push(sa, "offer", %{"sdp" => "v=0"})
    assert_reply ref, :ok
    assert_broadcast "offer", %{"sdp" => "v=0", "from" => _}
    ref = push(sa, "media", %{"video" => true})
    assert_reply ref, :ok
    assert_broadcast "media", %{"video" => true}
    ref = push(sa, "peer_joined", %{})
    assert_reply ref, :ok
    ref = push(sa, "offer", %{"sdp" => String.duplicate("x", 20_000)})
    assert_reply ref, :error, %{reason: "too_large"}
    ref = push(sa, "nope", %{})
    assert_reply ref, :error, %{reason: "unknown_event"}
  end

  test "admin socket and admin:sos channel need sos.read" do
    reader = admin(["sos.read"])
    other = admin(["news.read"])
    assert :error = connect(AdminSocket, %{"token" => token(user())})
    {:ok, s} = connect(AdminSocket, %{"token" => admin_token(reader)})
    assert {:ok, _, _} = subscribe_and_join(s, "admin:sos", %{})
    {:ok, s2} = connect(AdminSocket, %{"token" => admin_token(other)})
    assert {:error, _} = subscribe_and_join(s2, "admin:sos", %{})

    owner = user()
    {:ok, e, _} = SosBharat.Safety.Sos.create(owner, %{"countdown_s" => 5}, "adm-chan-0001")
    assert_push "event_created", %{sos_event_id: id}
    assert id == e.id
  end

  test "an area admin's admin:sos stream carries only SOS in its districts" do
    reader = admin(["sos.read"])

    {:ok, reader} =
      SosBharat.Admin.update_admin(admin(), reader, %{
        "scope" => "area",
        "areas" => [%{"kind" => "district", "state" => "Rajasthan", "city" => "Jaipur"}]
      })

    {:ok, s} = connect(AdminSocket, %{"token" => admin_token(reader)})
    {:ok, _, _} = subscribe_and_join(s, "admin:sos", %{})

    pune = user(city: "Pune", state: "Maharashtra")
    {:ok, _, _} = SosBharat.Safety.Sos.create(pune, %{"countdown_s" => 5}, "adm-chan-0002")
    refute_push "event_created", _, 200

    {:ok, e, _} = SosBharat.Safety.Sos.create(user(), %{"countdown_s" => 5}, "adm-chan-0003")
    assert_push "event_created", %{sos_event_id: id}
    assert id == e.id
  end
end
