defmodule SosBharatWeb.Admin.AdminCareTest do
  @moduledoc "§9.7 admin: post categories, banned phrases, moderation queue, check-in/trip stats."
  use SosBharatWeb.ConnCase, async: false
  import Ecto.Query

  alias SosBharat.{AuditLog, Repo}
  alias SosBharat.Care.{Checkin, CheckinSchedule, Trip}
  alias SosBharat.Community.{Category, Post}

  setup %{conn: conn} do
    on_exit(fn ->
      for k <- ~w(job help) do
        SosBharat.Cache.delete({:post_categories, k})
        SosBharat.Cache.delete({:post_category_labels, k})
      end

      SosBharat.Cache.delete(:banned_phrases)
    end)

    %{conn: conn, ca: admin_auth(conn, admin())}
  end

  defp audits(action),
    do: Repo.all(from a in AuditLog, where: a.action == ^action)

  describe "post categories" do
    test "list with counts, create, rename, turn off, public list keeps labels", %{
      ca: ca,
      conn: conn
    } do
      u = user()
      post_row(u, 0.0, %{kind: "job", details: %{"category" => "driver"}})

      jobs = get(ca, ~p"/api/v1/admin/post-categories", %{kind: "job"}) |> json_response(200)
      driver = Enum.find(jobs["data"], &(&1["key"] == "driver"))
      assert driver["posts_count"] == 1
      assert Enum.all?(jobs["data"], &(&1["kind"] == "job"))

      c =
        ca
        |> post(~p"/api/v1/admin/post-categories", %{
          kind: "job",
          key: "beautician",
          names: %{en: "Beautician", hi: "ब्यूटीशियन"}
        })
        |> json_response(201)

      assert c["active"]

      # the key can't change; names can
      u2 =
        ca
        |> patch(~p"/api/v1/admin/post-categories/#{c["id"]}", %{
          key: "x_new",
          names: %{en: "Beauty & salon"},
          active: false
        })
        |> json_response(200)

      assert u2["key"] == "beautician"
      assert u2["names"]["en"] == "Beauty & salon"
      refute u2["active"]

      # the public list still has it (for old posts' labels), marked inactive
      pub = get(conn, ~p"/api/v1/posts/categories", %{kind: "job"}) |> json_response(200)
      assert %{"active" => false} = Enum.find(pub["data"], &(&1["key"] == "beautician"))

      assert [_ | _] = audits("post_category.updated")
    end

    test "delete: free if unused, needs move_to if used, never 'other'", %{ca: ca} do
      u = user()
      p1 = post_row(u, 0.0, %{kind: "help", details: %{"category" => "ride"}})

      ride = Repo.get_by!(Category, kind: "help", key: "ride")
      other = Repo.get_by!(Category, kind: "help", key: "other")

      delete(ca, ~p"/api/v1/admin/post-categories/#{ride.id}") |> problem(409, "in_use")

      delete(ca, ~p"/api/v1/admin/post-categories/#{ride.id}", %{move_to: "nope"})
      |> problem(422)

      assert %{"moved_posts" => 1} =
               delete(ca, ~p"/api/v1/admin/post-categories/#{ride.id}", %{move_to: "other"})
               |> json_response(200)

      assert Repo.get!(Post, p1.id).details["category"] == "other"
      refute Repo.get(Category, ride.id)

      delete(ca, ~p"/api/v1/admin/post-categories/#{other.id}")
      |> problem(422, "fallback_category")

      patch(ca, ~p"/api/v1/admin/post-categories/#{other.id}", %{active: false})
      |> problem(422, "fallback_category")
    end

    test "needs config.write", %{conn: conn} do
      weak = admin_auth(conn, admin(~w(posts.read)))
      get(weak, ~p"/api/v1/admin/post-categories") |> problem(403)
      get(conn, ~p"/api/v1/admin/post-categories") |> problem(401)
    end
  end

  describe "banned phrases and the review queue" do
    test "add phrase → job held → shows in queue with reason → approve", %{ca: ca, conn: conn} do
      b =
        ca
        |> post(~p"/api/v1/admin/banned-phrases", %{phrase: "Registration  Fee"})
        |> json_response(201)

      post(ca, ~p"/api/v1/admin/banned-phrases", %{phrase: "registration  fee"}) |> problem(422)

      author = user()

      job =
        auth(conn, author)
        |> post(~p"/api/v1/posts", %{
          kind: "job",
          title: "Data entry",
          body: "Pay a registration fee of 999",
          lat: base_lat(),
          lng: base_lng(),
          details: %{category: "driver", type: "full_time", pay_period: "negotiable"}
        })
        |> json_response(201)

      assert job["status"] == "pending_review"

      [listed] =
        get(ca, ~p"/api/v1/admin/banned-phrases") |> json_response(200) |> Map.get("data")

      assert listed["id"] == b["id"]
      assert listed["hits_30d"] == 1

      queue =
        ca
        |> get(~p"/api/v1/admin/posts", %{
          status: "pending_review",
          kind: "job",
          category: "driver"
        })
        |> json_response(200)

      assert [%{"id" => id, "review_reason" => "banned_phrase: registration fee"}] = queue["data"]

      assert get(ca, ~p"/api/v1/admin/posts", %{category: "cook"})
             |> json_response(200)
             |> Map.get("data") ==
               []

      approved =
        ca
        |> patch(~p"/api/v1/admin/posts/#{id}", %{
          status: "active",
          reason: "Checked with employer"
        })
        |> json_response(200)

      assert approved["status"] == "active"
      assert [%{meta: %{"reason" => "Checked with employer"}}] = audits("post.moderated")

      delete(ca, ~p"/api/v1/admin/banned-phrases/#{b["id"]}") |> response(204)

      assert get(ca, ~p"/api/v1/admin/banned-phrases") |> json_response(200) |> Map.get("data") ==
               []
    end
  end

  describe "care stats and investigate" do
    setup do
      u = user(name: "Kamla Devi")
      c = contact(u, user())
      today = SosBharat.Clock.today_ist()

      Repo.insert!(%CheckinSchedule{
        user_id: u.id,
        window_start: ~T[07:00:00],
        deadline: ~T[10:00:00],
        notify_contact_ids: [c.id]
      })

      Repo.insert!(%Checkin{user_id: u.id, day: today, status: "ok", ok_at: DateTime.utc_now()})

      Repo.insert!(%Checkin{
        user_id: u.id,
        day: Date.add(today, -1),
        status: "missed",
        alerted_at: DateTime.utc_now()
      })

      Repo.insert!(%Trip{
        user_id: u.id,
        destination: SosBharat.Geo.point(base_lat(), base_lng()),
        destination_label: "Home",
        expected_arrival_at: DateTime.utc_now(),
        status: "arrived",
        ended_at: DateTime.utc_now()
      })

      %{u: u}
    end

    test "aggregates only", %{ca: ca} do
      s = get(ca, ~p"/api/v1/admin/care/stats", %{days: 14}) |> json_response(200)
      assert s["checkins"]["enabled_users"] == 1
      assert s["checkins"]["missed_7d"] == 1
      assert s["checkins"]["alerts_7d"] == 1
      assert s["checkins"]["ok_rate_7d"] == 0.5
      assert length(s["checkins"]["daily"]) == 14
      assert s["trips"]["started_7d"] == 1
      assert s["trips"]["arrived_7d"] == 1
      refute inspect(s) =~ "Kamla"
    end

    test "investigate needs a reason and the permission, and is audited", %{
      ca: ca,
      conn: conn,
      u: u
    } do
      post(ca, ~p"/api/v1/admin/care/investigate", %{user_id: u.id, reason: "why"})
      |> problem(422)

      r =
        ca
        |> post(~p"/api/v1/admin/care/investigate", %{
          user_id: u.id,
          reason: "Family called the helpline, worried"
        })
        |> json_response(200)

      assert length(r["checkins"]) == 2
      assert [%{"destination_label" => "Home", "status" => "arrived"}] = r["trips"]

      assert [%{meta: %{"reason" => "Family called the helpline, worried"}}] =
               audits("care.investigated")

      reader = admin_auth(conn, admin(~w(care.read)))
      get(reader, ~p"/api/v1/admin/care/stats") |> json_response(200)

      post(reader, ~p"/api/v1/admin/care/investigate", %{
        user_id: u.id,
        reason: "Just looking around"
      })
      |> problem(403)
    end
  end
end
