defmodule SosBharatWeb.MediaControllerTest do
  use SosBharatWeb.ConnCase, async: false

  setup %{conn: conn} do
    a = user(name: "A")
    b = user(name: "B")
    %{a: a, b: b, ca: auth(conn, a), cb: auth(conn, b)}
  end

  test "uploads: allow-list, size, complete and ownership", %{ca: ca, cb: cb} do
    expect(SosBharat.StorageMock, :presign_put, fn key, "image/jpeg", 1000 ->
      {:ok,
       %{
         url: "https://s3.test/#{key}",
         method: "PUT",
         headers: %{},
         expires_at: DateTime.utc_now()
       }}
    end)

    u =
      ca
      |> post(~p"/api/v1/uploads", %{purpose: "post", content_type: "image/jpeg", size: 1000})
      |> json_response(201)

    assert u["method"] == "PUT"
    assert u["key"] =~ "post/"

    ca
    |> post(~p"/api/v1/uploads", %{purpose: "post", content_type: "text/html", size: 10})
    |> problem(422)

    ca
    |> post(~p"/api/v1/uploads", %{purpose: "post", content_type: "image/png", size: 50_000_000})
    |> problem(422)

    ca
    |> post(~p"/api/v1/uploads", %{purpose: "hack", content_type: "image/png", size: 10})
    |> problem(422)

    cb |> post(~p"/api/v1/uploads/#{u["upload_id"]}/complete") |> problem(404)

    expect(SosBharat.StorageMock, :exists?, fn _ -> false end)
    ca |> post(~p"/api/v1/uploads/#{u["upload_id"]}/complete") |> problem(422)
    expect(SosBharat.StorageMock, :exists?, fn _ -> true end)

    assert %{"status" => "complete"} =
             ca |> post(~p"/api/v1/uploads/#{u["upload_id"]}/complete") |> json_response(200)
  end

  test "ICE servers carry coturn HMAC credentials", %{a: a, ca: ca} do
    body = ca |> get(~p"/api/v1/calls/ice") |> json_response(200)
    assert %{"ice_servers" => servers, "ttl" => ttl} = body
    turn = Enum.find(servers, &Map.has_key?(&1, "credential"))
    [expiry, uid] = String.split(turn["username"], ":")
    assert uid == "#{a.id}"
    assert String.to_integer(expiry) > System.system_time(:second)
    secret = Application.fetch_env!(:sos_bharat, :calls)[:turn_secret]
    assert turn["credential"] == Base.encode64(:crypto.mac(:hmac, :sha, secret, turn["username"]))
    assert ttl > 0
  end

  test "calls only between contacts; ownership of call actions", %{a: a, b: b, ca: ca, cb: cb} do
    ca |> post(~p"/api/v1/calls", %{callee_id: b.id}) |> problem(403)
    ca |> post(~p"/api/v1/calls", %{callee_id: a.id}) |> problem(422)
    contact(a, b)
    call = ca |> post(~p"/api/v1/calls", %{callee_id: b.id, video: true}) |> json_response(201)
    id = call["call"]["id"]
    stranger = auth(build_conn(), user())
    stranger |> post(~p"/api/v1/calls/#{id}/accept") |> problem(404)

    assert %{"call" => %{"status" => "active"}} =
             cb |> post(~p"/api/v1/calls/#{id}/accept") |> json_response(200)

    assert %{"call" => %{"status" => "ended"}} =
             ca |> post(~p"/api/v1/calls/#{id}/end") |> json_response(200)
  end
end
