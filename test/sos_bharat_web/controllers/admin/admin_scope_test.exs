defmodule SosBharatWeb.AdminScopeTest do
  @moduledoc "District/state-scoped admins (docs/moderation.md phase 2): plain ranges, no geo."
  use SosBharatWeb.ConnCase, async: false

  alias SosBharat.Admin

  @all_read ~w(stats.read sos.read sos.manage sos.watch users.read users.block posts.read
    posts.moderate shops.read audit.read feedback.read config.read notify.send)

  setup do
    jaipur = user(city: "Jaipur", state: "Rajasthan")
    ajmer = user(city: "Ajmer", state: "Rajasthan")
    pune = user(city: "Pune", state: "Maharashtra")
    %{jaipur: jaipur, ajmer: ajmer, pune: pune}
  end

  defp scoped(areas) do
    a = admin(@all_read)
    {:ok, a} = Admin.update_admin(admin(), a, %{"scope" => "area", "areas" => areas})
    a
  end

  defp ids(conn, path),
    do: conn |> get(path) |> json_response(200) |> Map.fetch!("data") |> Enum.map(& &1["id"])

  test "saving areas: districts and states by name or LGD code; bad ones are refused", %{
    conn: conn
  } do
    a = admin(@all_read)
    conn = admin_auth(conn, admin())

    body =
      conn
      |> patch(~p"/api/v1/admin/admins/#{a.id}", %{
        scope: "area",
        areas: [
          %{kind: "district", state: "rajasthan", city: "jaipur"},
          %{kind: "district", state: "Maharashtra", district_code: 490},
          %{kind: "state", state: "Goa"}
        ]
      })
      |> json_response(200)

    assert body["scope"] == "area"

    assert [
             %{"kind" => "district", "label" => "Jaipur, Rajasthan", "district_code" => 102},
             %{"kind" => "district", "city" => "Pune", "state" => "Maharashtra"},
             %{"kind" => "state", "state" => "Goa"}
           ] = body["areas"]

    for bad <- [
          %{kind: "district", state: "Rajasthan", city: "Pune"},
          %{kind: "district", state: "Rajasthan", district_code: 490},
          %{kind: "state", state: "Atlantis"},
          %{kind: "circle", center: %{lat: 26.9, lng: 75.8}, radius_m: 1000}
        ] do
      conn |> patch(~p"/api/v1/admin/admins/#{a.id}", %{areas: [bad]}) |> problem(422)
    end

    # A refused save changes nothing.
    assert [_, _, _] = Repo.preload(a, :grants, force: true).grants
  end

  test "a district admin sees only that district", %{conn: conn} = ctx do
    conn = admin_auth(conn, scoped([%{kind: "district", state: "Rajasthan", city: "Jaipur"}]))

    assert ids(conn, ~p"/api/v1/admin/users") == [ctx.jaipur.id]
    assert conn |> get(~p"/api/v1/admin/users/#{ctx.jaipur.id}") |> json_response(200)
    conn |> get(~p"/api/v1/admin/users/#{ctx.ajmer.id}") |> problem(404)
    conn |> post(~p"/api/v1/admin/users/#{ctx.pune.id}/block", %{reason: "x"}) |> problem(404)

    mine = post_row(ctx.jaipur)
    other = post_row(ctx.pune)
    assert ids(conn, ~p"/api/v1/admin/posts") == [mine.id]
    conn |> patch(~p"/api/v1/admin/posts/#{other.id}", %{status: "hidden"}) |> problem(404)

    assert conn
           |> patch(~p"/api/v1/admin/posts/#{mine.id}", %{status: "hidden"})
           |> json_response(200)

    sos_in = sos_event(ctx.jaipur)
    sos_out = sos_event(ctx.pune)
    assert ids(conn, ~p"/api/v1/admin/sos-events") == [sos_in.id]
    conn |> get(~p"/api/v1/admin/sos-events/#{sos_out.id}") |> problem(404)
    conn |> post(~p"/api/v1/admin/sos-events/#{sos_out.id}/resolve") |> problem(404)

    shop_in = shop(ctx.jaipur)
    shop(ctx.pune)
    assert ids(conn, ~p"/api/v1/admin/shops") == [shop_in.id]
  end

  test "a state admin sees every district of the state", %{conn: conn} = ctx do
    conn = admin_auth(conn, scoped([%{kind: "state", state: "Rajasthan"}]))

    assert Enum.sort(ids(conn, ~p"/api/v1/admin/users")) ==
             Enum.sort([ctx.jaipur.id, ctx.ajmer.id])
  end

  test "an area admin with no areas sees nothing; global admins see everything", %{conn: conn} do
    assert ids(admin_auth(conn, scoped([])), ~p"/api/v1/admin/users") == []
    assert length(ids(admin_auth(conn, admin(@all_read)), ~p"/api/v1/admin/users")) == 3
  end

  test "reports, stats, heatmap and broadcast are limited to the range", %{conn: conn} = ctx do
    a = scoped([%{kind: "district", state: "Rajasthan", city: "Jaipur"}])
    conn = admin_auth(conn, a)

    for author <- [ctx.jaipur, ctx.pune] do
      p = post_row(author)

      %SosBharat.Community.PostReport{post_id: p.id, reporter_id: ctx.ajmer.id, reason: "spam"}
      |> Repo.insert!()
    end

    assert [%{"post" => %{"user" => %{"id" => author}}}] =
             conn |> get(~p"/api/v1/admin/reports") |> json_response(200) |> Map.fetch!("data")

    assert author == ctx.jaipur.id

    sos_event(ctx.jaipur)
    sos_event(ctx.pune)
    stats = conn |> get(~p"/api/v1/admin/stats/overview") |> json_response(200)
    assert stats["totals"]["sos_active"] == 1
    assert Enum.sum(Enum.map(stats["series"], & &1["sos_created"])) == 1
    assert Enum.sum(Enum.map(stats["series"], & &1["signups"])) == 1

    assert %{"cells" => [%{"count" => 1}]} =
             conn |> get(~p"/api/v1/admin/stats/heatmap") |> json_response(200)

    assert %{"audience" => 1} =
             conn
             |> post(~p"/api/v1/admin/notifications/broadcast", %{
               title: "Hi",
               body: "Hello",
               audience: %{all: true},
               dry_run: true
             })
             |> json_response(200)
  end

  test "global-only sections are 403 for scoped admins; the audit log shows only their own", %{
    conn: conn
  } do
    a = scoped([%{kind: "state", state: "Rajasthan"}])
    conn = admin_auth(conn, a)

    for path <- ~w(/api/v1/admin/config /api/v1/admin/admins /api/v1/admin/roles
                   /api/v1/admin/news /api/v1/admin/leaderboard) do
      conn |> get(path) |> problem(403, "global_only")
    end

    SosBharat.AuditLog.record({:admin, admin().id}, "something.else", nil)
    SosBharat.AuditLog.record({:admin, a.id}, "mine", nil)

    rows = conn |> get(~p"/api/v1/admin/audit-log") |> json_response(200) |> Map.fetch!("data")
    assert rows != []
    assert Enum.all?(rows, &(&1["actor_id"] == a.id))
    refute Enum.any?(rows, &(&1["action"] == "something.else"))
  end

  test "/admin/me returns scope and areas", %{conn: conn} do
    a = scoped([%{kind: "district", state: "Rajasthan", city: "Jaipur"}])

    assert %{"scope" => "area", "areas" => [%{"label" => "Jaipur, Rajasthan"}]} =
             conn |> admin_auth(a) |> get(~p"/api/v1/admin/me") |> json_response(200)
  end
end
