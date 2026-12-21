defmodule SosBharatWeb.ProfilePlaceTest do
  @moduledoc "Mandatory state and district (city) on the profile and on posts (docs/moderation.md §1)."
  use SosBharatWeb.ConnCase, async: false

  alias SosBharat.Accounts.User
  alias SosBharat.Community.Post
  alias SosBharat.Repo

  describe "profile city/state" do
    test "profile is complete only with state and a district of it", %{conn: conn} do
      u = user(city: nil, state: nil)
      conn = auth(conn, u)

      assert %{"profile_complete" => false} = conn |> get(~p"/api/v1/me") |> json_response(200)

      body =
        conn
        |> patch(~p"/api/v1/me", %{city: "  new   delhi ", state: "delhi"})
        |> json_response(200)

      assert body["city"] == "New Delhi"
      assert body["state"] == "Delhi"
      assert body["profile_complete"] == true
    end

    test "state must be listed and the city one of its districts", %{conn: conn} do
      conn = auth(conn, user())
      conn |> patch(~p"/api/v1/me", %{state: "Atlantis"}) |> problem(422)
      conn |> patch(~p"/api/v1/me", %{city: "Bangalore"}) |> problem(422)
      # Pune is a district, but of Maharashtra, not of the user's Rajasthan.
      conn |> patch(~p"/api/v1/me", %{city: "Pune"}) |> problem(422)
      # Changing state alone leaves a city that isn't one of its districts.
      conn |> patch(~p"/api/v1/me", %{state: "Maharashtra"}) |> problem(422)

      assert %{"city" => "Pune", "state" => "Maharashtra"} =
               conn
               |> patch(~p"/api/v1/me", %{state: "Maharashtra", city: "pune"})
               |> json_response(200)
    end

    test "city and state can be changed but not cleared", %{conn: conn} do
      conn = auth(conn, user())
      conn |> patch(~p"/api/v1/me", %{city: ""}) |> problem(422)
      conn |> patch(~p"/api/v1/me", %{state: nil}) |> problem(422)

      assert %{"city" => "Ajmer"} =
               conn |> patch(~p"/api/v1/me", %{city: "Ajmer"}) |> json_response(200)
    end

    test "users from v2 (no or free-text city) can still change other fields", %{conn: conn} do
      for u <- [user(city: nil, state: nil), user(city: "Bangalore", state: "Karnataka")] do
        assert %{"locale" => "hi", "profile_complete" => false} =
                 conn |> auth(u) |> patch(~p"/api/v1/me", %{locale: "hi"}) |> json_response(200)
      end
    end

    test "admin city fix is normalised the same way", %{conn: conn} do
      u = user()
      conn = admin_auth(conn, admin())

      conn
      |> patch(~p"/api/v1/admin/users/#{u.id}", %{city: " ajmer ", state: "RAJASTHAN"})
      |> json_response(200)

      assert %User{city: "Ajmer", state: "Rajasthan"} = Repo.get!(User, u.id)
      conn |> patch(~p"/api/v1/admin/users/#{u.id}", %{state: "Nowhere"}) |> problem(422)
      conn |> patch(~p"/api/v1/admin/users/#{u.id}", %{city: "Jaipur City"}) |> problem(422)
    end
  end

  test "a post records its author's state and city", %{conn: conn} do
    u = user(city: "Udaipur", state: "Rajasthan")

    %{"id" => id} =
      conn
      |> auth(u)
      |> post(~p"/api/v1/posts", %{
        kind: "post",
        title: "Water supply off",
        body: "No water since morning in sector 4",
        lat: 24.58,
        lng: 73.71
      })
      |> json_response(201)

    assert %Post{state: "Rajasthan", city: "Udaipur"} = Repo.get!(Post, id)
  end

  describe "GET /places/districts" do
    test "lists a state's districts (LGD) by name, any capitalisation", %{conn: conn} do
      %{"data" => ds} =
        conn |> get(~p"/api/v1/places/districts?state=rajasthan") |> json_response(200)

      names = Enum.map(ds, & &1["name"])
      assert "Jaipur" in names and "Udaipur" in names
      assert names == Enum.sort(names)
      assert %{"code" => 102, "name" => "Jaipur"} in ds

      assert %{"data" => []} =
               conn |> get(~p"/api/v1/places/districts?state=Atlantis") |> json_response(200)

      conn |> get(~p"/api/v1/places/districts") |> problem(422)
    end

    test "the bundled list covers every state and UT" do
      for s <- User.states(), do: assert(SosBharat.Geo.Districts.for_state(s) != [], s)
      assert SosBharat.Geo.Districts.count() > 700
    end
  end
end
