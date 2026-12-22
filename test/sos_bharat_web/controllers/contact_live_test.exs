defmodule SosBharatWeb.ContactLiveTest do
  @moduledoc "Open apps hear at once when a contact link changes (`care_update`)."
  use SosBharatWeb.ConnCase, async: true

  test "accepting, trusting and removing reach the other person", %{conn: conn} do
    asha = user(name: "Asha Sharma")
    kavita = user(name: "Kavita Rao")
    {ca, ck} = {auth(conn, asha), auth(conn, kavita)}
    for u <- [asha, kavita], do: SosBharatWeb.Endpoint.subscribe("user:#{u.id}")

    hears = fn user, event ->
      topic = "user:#{user.id}"
      assert_receive %Phoenix.Socket.Broadcast{event: ^event, topic: ^topic}
      refute_received %Phoenix.Socket.Broadcast{}
    end

    c =
      post(ca, ~p"/api/v1/me/contacts", %{name: "Kavita", phone: kavita.phone})
      |> json_response(201)

    hears.(kavita, "contact_request")

    post(ck, ~p"/api/v1/me/contact-requests/#{c["id"]}/accept") |> json_response(200)
    hears.(asha, "care_update")

    patch(ca, ~p"/api/v1/me/contacts/#{c["id"]}", %{can_raise_sos: true}) |> json_response(200)
    hears.(kavita, "care_update")

    # Nothing changes for the other person: no event.
    patch(ca, ~p"/api/v1/me/contacts/#{c["id"]}", %{is_primary: true}) |> json_response(200)
    refute_received %Phoenix.Socket.Broadcast{}

    delete(ca, ~p"/api/v1/me/contacts/#{c["id"]}") |> response(204)
    hears.(kavita, "care_update")
  end
end
