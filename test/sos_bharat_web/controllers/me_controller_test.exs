defmodule SosBharatWeb.MeControllerTest do
  use SosBharatWeb.ConnCase, async: false

  setup %{conn: conn} do
    u = user(name: nil, age_group: nil)
    %{u: u, conn: auth(conn, u)}
  end

  test "update profile and settings", %{conn: conn} do
    body =
      conn
      |> patch(~p"/api/v1/me", %{name: "Meera", age_group: "woman_18_35", city: "Jaipur"})
      |> json_response(200)

    assert body["name"] == "Meera"
    assert body["profile_complete"] == true

    body =
      conn
      |> patch(~p"/api/v1/me/settings", %{is_volunteer: true, sos_record: true})
      |> json_response(200)

    assert body["is_volunteer"] == true
  end

  test "422 on invalid age group", %{conn: conn} do
    conn |> patch(~p"/api/v1/me", %{age_group: "dragon"}) |> problem(422)
  end

  test "device upsert, accessories and activity", %{conn: conn} do
    assert conn
           |> put(~p"/api/v1/me/devices/current", %{
             device_uid: "abc12345",
             platform: "android",
             push_token: "t1"
           })
           |> json_response(200)

    acc =
      conn
      |> post(~p"/api/v1/me/accessories", %{name: "Band", kind: "ble_button", identifier: "AA:BB"})
      |> json_response(201)

    assert [%{"id" => _}] =
             conn |> get(~p"/api/v1/me/accessories") |> json_response(200) |> Map.fetch!("data")

    assert conn |> delete(~p"/api/v1/me/accessories/#{acc["id"]}") |> response(204)
    assert %{"counted" => _} = conn |> post(~p"/api/v1/me/activity") |> json_response(200)
  end

  test "referrals, usage, points, certificate", %{conn: conn} do
    assert %{"code" => _, "link" => _} =
             conn |> get(~p"/api/v1/me/referrals") |> json_response(200)

    assert conn |> get(~p"/api/v1/me/usage") |> json_response(200)
    assert conn |> get(~p"/api/v1/me/points") |> json_response(200)
    assert conn |> get(~p"/api/v1/me/certificate") |> json_response(200)
  end

  test "deletion request and cancel", %{conn: conn} do
    assert %{"status" => "delete_requested"} =
             conn |> post(~p"/api/v1/me/deletion", %{reason: "x"}) |> json_response(200)

    assert %{"status" => "active"} = conn |> delete(~p"/api/v1/me/deletion") |> json_response(200)
  end

  test "public profile", %{conn: conn, u: u} do
    assert %{"id" => id} = conn |> get(~p"/api/v1/users/#{u.id}") |> json_response(200)
    assert id == u.id
    refute Map.has_key?(conn |> get(~p"/api/v1/users/#{u.id}") |> json_response(200), "phone")
    conn |> get(~p"/api/v1/users/999999999") |> problem(404)
  end
end
