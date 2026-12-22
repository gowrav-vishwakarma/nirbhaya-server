defmodule SosBharatWeb.ModerationTest do
  @moduledoc "Community moderators (docs/moderation.md phase 3): ranks, range, actions, controls."
  use SosBharatWeb.ConnCase, async: false

  alias SosBharat.{Moderation, Settings}
  alias SosBharat.Community.{Comment, PostReport}
  alias SosBharat.Moderation.{Action, Grant, Nomination}
  alias SosBharat.Moderation.Workers.Promote

  setup do
    on_exit(fn -> SosBharat.Cache.clear() end)
    :ok
  end

  defp grant(user, rank, attrs \\ %{}) do
    {level, extra} =
      case rank do
        "national" -> {"national", %{}}
        "state" -> {"state", %{state: user.state}}
        _ -> {"district", %{state: user.state, district_code: user.district_code}}
      end

    %Grant{
      user_id: user.id,
      rank: rank,
      level: level,
      label: "x",
      source: "appointed",
      rank_since: DateTime.utc_now(),
      rights: Moderation.template(rank)["rights"]
    }
    |> struct(extra)
    |> struct(attrs)
    |> Repo.insert!()
  end

  defp comment(post, author),
    do: Repo.insert!(%Comment{post_id: post.id, user_id: author.id, body: "rude"})

  defp report(post, reporter),
    do: Repo.insert!(%PostReport{post_id: post.id, reporter_id: reporter.id, reason: "spam"})

  defp old, do: DateTime.add(DateTime.utc_now(), -60 * 86_400, :second)

  describe "promotion job" do
    test "grants district_1 to eligible adults only, and nominates for higher ranks" do
      ok = user(points: 600, inserted_at: old(), verified_at: old())
      few = user(points: 100, inserted_at: old(), verified_at: old())
      young = user(points: 900, verified_at: old())
      minor = user(points: 900, inserted_at: old(), verified_at: old(), age_group: "girl_13_18")

      blocked =
        user(points: 900, inserted_at: old(), verified_at: old(), mod_promotion_blocked: true)

      muted =
        user(points: 900, inserted_at: old(), verified_at: old(), muted_until: DateTime.utc_now())

      assert {:ok, %{granted: 1}} = perform_job(Promote, %{})

      assert %Grant{rank: "district_1", level: "district", district_code: 102, source: "points"} =
               Moderation.community_grant(ok)

      for u <- [few, young, minor, blocked, muted], do: refute(Moderation.community_grant(u))

      # Held long enough with enough points: a nomination, not a promotion.
      senior = user(points: 5000)
      grant(senior, "district_1", rank_since: DateTime.add(DateTime.utc_now(), -61 * 86_400))
      assert {:ok, %{nominated: 1}} = perform_job(Promote, %{})
      assert [%Nomination{rank: "district_2", status: "pending"}] = Repo.all(Nomination)
      assert Moderation.community_grant(senior).rank == "district_1"
      # No duplicate while pending.
      assert {:ok, %{nominated: 0}} = perform_job(Promote, %{})
    end

    test "is off with moderation.enabled false" do
      user(points: 600, inserted_at: old(), verified_at: old())
      Settings.put("moderation.enabled", false)
      assert {:ok, :disabled} = perform_job(Promote, %{})
    end
  end

  describe "app Moderate API" do
    setup %{conn: conn} do
      mod = user(name: "Mod")
      g = grant(mod, "district_1")
      author = user(name: "Author")
      pune = user(city: "Pune", state: "Maharashtra")
      %{mod: mod, g: g, author: author, pune: pune, cm: auth(conn, mod)}
    end

    test "me shows rank, rights and cap; non-moderators get none", %{cm: cm, conn: conn} do
      assert %{"moderator" => true, "rights" => rights, "cap" => %{"limit" => 30, "used" => 0}} =
               cm |> get(~p"/api/v1/mod/me") |> json_response(200)

      assert "comments.remove" in rights

      assert %{"moderator" => false, "rights" => []} =
               conn |> auth(user()) |> get(~p"/api/v1/mod/me") |> json_response(200)
    end

    test "reports in range: list, dismiss, escalate; hold needs posts.hold", ctx do
      inside = post_row(ctx.author)
      outside = post_row(ctx.pune)
      mine = post_row(ctx.mod)
      r1 = report(inside, ctx.pune)
      report(outside, ctx.author)
      report(mine, ctx.author)
      r2 = report(post_row(ctx.author), ctx.pune)

      assert [%{"id" => id1}, %{"id" => id2}] =
               ctx.cm |> get(~p"/api/v1/mod/reports") |> json_response(200) |> Map.fetch!("data")

      assert Enum.sort([id1, id2]) == Enum.sort([r1.id, r2.id])

      assert %{"action" => "dismiss_report"} =
               ctx.cm
               |> post(~p"/api/v1/mod/reports/#{r1.id}/resolve", %{
                 action: "dismiss",
                 reason: "fine"
               })
               |> json_response(200)

      assert %PostReport{status: "resolved", resolved_by_user_id: mid} =
               Repo.get(PostReport, r1.id)

      assert mid == ctx.mod.id

      ctx.cm
      |> post(~p"/api/v1/mod/reports/#{r1.id}/resolve", %{action: "dismiss"})
      |> problem(409)

      ctx.cm
      |> post(~p"/api/v1/mod/reports/#{r2.id}/resolve", %{action: "hold_post"})
      |> problem(403)

      assert %{"action" => "escalate_report"} =
               ctx.cm
               |> post(~p"/api/v1/mod/reports/#{r2.id}/resolve", %{action: "escalate"})
               |> json_response(200)

      assert %PostReport{status: "open", escalated_at: %DateTime{}} = Repo.get(PostReport, r2.id)

      assert ctx.cm |> get(~p"/api/v1/mod/reports") |> json_response(200) |> Map.fetch!("data") ==
               []
    end

    test "a held post takes its other reports along; undo brings them back", ctx do
      Repo.delete!(ctx.g)
      grant(ctx.mod, "district_2")
      p = post_row(ctx.author)
      [r1, r2] = for u <- [ctx.pune, user()], do: report(p, u)

      queue = fn ->
        ctx.cm
        |> get(~p"/api/v1/mod/reports")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])
        |> Enum.sort()
      end

      assert queue.() == Enum.sort([r1.id, r2.id])

      held =
        ctx.cm
        |> post(~p"/api/v1/mod/reports/#{r1.id}/resolve", %{action: "hold_post"})
        |> json_response(200)

      assert queue.() == []

      # The moderator can still look at it; other people can't.
      assert ctx.cm |> get(~p"/api/v1/posts/#{p.id}") |> json_response(200)

      assert ctx.author
             |> then(&auth(build_conn(), &1))
             |> get(~p"/api/v1/posts/#{p.id}")
             |> json_response(200)

      build_conn() |> auth(ctx.pune) |> get(~p"/api/v1/posts/#{p.id}") |> problem(404)

      assert {:ok, _} = Moderation.reverse({:admin, admin()}, held["id"], "fine")
      assert queue.() == Enum.sort([r1.id, r2.id])
    end

    test "open apps are told when posting is paused or allowed, and when a grant changes", ctx do
      Repo.delete!(ctx.g)
      g = grant(ctx.mod, "district_2")
      for u <- [ctx.author, ctx.mod], do: SosBharatWeb.Endpoint.subscribe("user:#{u.id}")
      author = "user:#{ctx.author.id}"
      mod = "user:#{ctx.mod.id}"

      a =
        ctx.cm
        |> post(~p"/api/v1/mod/users/#{ctx.author.id}/mute", %{hours: 2})
        |> json_response(200)

      assert_receive %{topic: ^author, event: "account_update"}
      staff = admin()
      assert {:ok, _} = Moderation.reverse({:admin, staff}, a["id"], nil)
      assert_receive %{topic: ^author, event: "account_update"}

      assert {:ok, _} =
               Moderation.Admin.update(staff, g.id, %{"action" => "suspend", "reason" => "x"})

      assert_receive %{topic: ^mod, event: "account_update"}

      ctx.cm |> post(~p"/api/v1/mod/users/#{ctx.author.id}/mute", %{hours: 2}) |> problem(403)
      refute_receive %{topic: ^author, event: "account_update"}, 50
    end

    test "remove comments in range only, never their own", ctx do
      p = post_row(ctx.author)
      c = comment(p, ctx.author)
      far = comment(post_row(ctx.pune), ctx.pune)
      own = comment(p, ctx.mod)

      ctx.cm |> delete(~p"/api/v1/mod/comments/#{far.id}") |> problem(404)
      ctx.cm |> delete(~p"/api/v1/mod/comments/#{own.id}") |> problem(403, "own_content")

      assert %{"action" => "remove_comment"} =
               ctx.cm
               |> delete(~p"/api/v1/mod/comments/#{c.id}", %{reason: "abuse"})
               |> json_response(200)

      assert Repo.get(Comment, c.id).status == "hidden"
      ctx.cm |> delete(~p"/api/v1/mod/comments/#{c.id}") |> problem(404)
    end

    test "district_2 mutes up to 24 h; a muted user can read but not post", ctx do
      Repo.delete!(ctx.g)
      grant(ctx.mod, "district_2")
      ca = auth(build_conn(), ctx.author)

      ctx.cm |> post(~p"/api/v1/mod/users/#{ctx.author.id}/mute", %{hours: 48}) |> problem(422)
      ctx.cm |> post(~p"/api/v1/mod/users/#{ctx.pune.id}/mute", %{hours: 2}) |> problem(404)

      assert %{"action" => "mute_user"} =
               ctx.cm
               |> post(~p"/api/v1/mod/users/#{ctx.author.id}/mute", %{hours: 2, reason: "spam"})
               |> json_response(200)

      ca
      |> post(~p"/api/v1/posts", %{kind: "post", title: "Hello there", body: "Some text"})
      |> problem(403, "muted")

      assert ca |> get(~p"/api/v1/posts/feed") |> json_response(200)

      # /me says until when, so the app can tell them up front.
      assert %{"muted_until" => until} = ca |> get(~p"/api/v1/me") |> json_response(200)
      refute is_nil(until)

      # A moderator can't mute an equal or higher rank.
      peer = user()
      grant(peer, "state")

      ctx.cm
      |> post(~p"/api/v1/mod/users/#{peer.id}/mute", %{hours: 1})
      |> problem(403, "outranked")
    end

    test "a higher rank reverses; enough reversals auto-suspend the moderator", ctx do
      Settings.put("moderation.auto_suspend", %{"window" => 4, "min_actions" => 2, "rate" => 0.5})
      boss = user()
      grant(boss, "state")
      cb = auth(build_conn(), boss)
      p = post_row(ctx.author)
      [c1, c2] = for _ <- 1..2, do: comment(p, ctx.author)

      ids =
        for c <- [c1, c2] do
          ctx.cm
          |> delete(~p"/api/v1/mod/comments/#{c.id}")
          |> json_response(200)
          |> Map.fetch!("id")
        end

      # The district moderator can't reverse; their own action is refused too.
      ctx.cm |> post(~p"/api/v1/mod/actions/#{hd(ids)}/reverse") |> problem(403)

      assert [_, _] =
               cb
               |> get(~p"/api/v1/mod/actions", %{view: "reviewable"})
               |> json_response(200)
               |> Map.fetch!("data")

      for id <- ids do
        assert %{"reversed" => true} =
                 cb
                 |> post(~p"/api/v1/mod/actions/#{id}/reverse", %{reason: "fine"})
                 |> json_response(200)
      end

      assert Repo.get(Comment, c1.id).status == "active"

      assert %Grant{status: "suspended", reason: "auto: " <> _} =
               Moderation.community_grant(ctx.mod)

      ctx.cm
      |> delete(~p"/api/v1/mod/comments/#{comment(p, ctx.author).id}")
      |> problem(403, "not_moderator")
    end

    test "moderators are anonymous unless moderation.show_badge is on", ctx do
      card = fn -> ctx.cm |> get(~p"/api/v1/users/#{ctx.mod.id}") |> json_response(200) end
      assert %{"badges" => []} = card.()

      Settings.put("moderation.show_badge", true)
      SosBharat.Cache.clear()
      assert %{"badges" => ["moderator"]} = card.()

      # Suspended: no badge.
      ctx.g |> Ecto.Changeset.change(status: "suspended") |> Repo.update!()
      SosBharat.Cache.clear()
      assert %{"badges" => []} = card.()
    end

    test "the daily cap and the kill switch", ctx do
      Settings.put("moderation.ranks", %{"district_1" => %{"daily_cap" => 1}})
      p = post_row(ctx.author)

      assert ctx.cm
             |> delete(~p"/api/v1/mod/comments/#{comment(p, ctx.author).id}")
             |> json_response(200)

      ctx.cm
      |> delete(~p"/api/v1/mod/comments/#{comment(p, ctx.author).id}")
      |> problem(429, "daily_cap")

      Settings.put("moderation.enabled", false)

      ctx.cm
      |> delete(~p"/api/v1/mod/comments/#{comment(p, ctx.author).id}")
      |> problem(403, "moderation_disabled")
    end

    test "moving to another district suspends the grant", ctx do
      assert ctx.cm
             |> patch(~p"/api/v1/me", %{state: "Maharashtra", city: "Pune"})
             |> json_response(200)

      assert %Grant{status: "suspended", reason: "moved"} = Moderation.community_grant(ctx.mod)
    end
  end

  describe "admin controls" do
    setup %{conn: conn} do
      u = user(name: "Candidate", points: 4000)
      %{u: u, ca: admin_auth(conn, admin())}
    end

    test "appoint, suspend, unsuspend, restrict, narrow, demote, revoke", %{u: u, ca: ca} = ctx do
      assert %{"id" => id, "rank" => "state", "label" => "Rajasthan", "user" => %{"id" => uid}} =
               ca
               |> post(~p"/api/v1/admin/moderators", %{user_id: u.id, rank: "state"})
               |> json_response(201)

      assert uid == u.id

      assert [%{"id" => ^id}] =
               ca |> get(~p"/api/v1/admin/moderators") |> json_response(200) |> Map.fetch!("data")

      ca |> patch(~p"/api/v1/admin/moderators/#{id}", %{action: "suspend"}) |> problem(422)

      assert %{"status" => "suspended"} =
               ca
               |> patch(~p"/api/v1/admin/moderators/#{id}", %{action: "suspend", reason: "check"})
               |> json_response(200)

      assert %{"status" => "active"} =
               ca
               |> patch(~p"/api/v1/admin/moderators/#{id}", %{action: "unsuspend"})
               |> json_response(200)

      assert %{"rights" => rights, "removed_rights" => ["users.mute"]} =
               ca
               |> patch(~p"/api/v1/admin/moderators/#{id}", %{
                 action: "restrict",
                 removed_rights: ["users.mute"]
               })
               |> json_response(200)

      refute "users.mute" in rights

      ca
      |> patch(~p"/api/v1/admin/moderators/#{id}", %{action: "narrow", district_code: 490})
      |> problem(422)

      assert %{"level" => "district", "label" => "Ajmer, Rajasthan"} =
               ca
               |> patch(~p"/api/v1/admin/moderators/#{id}", %{action: "narrow", district_code: 86})
               |> json_response(200)

      assert %{"rank" => "district_1"} =
               ca
               |> patch(~p"/api/v1/admin/moderators/#{id}", %{
                 action: "demote",
                 rank: "district_1",
                 reason: "misuse"
               })
               |> json_response(200)

      assert %{"status" => "revoked"} =
               ca
               |> patch(~p"/api/v1/admin/moderators/#{id}", %{action: "revoke", reason: "done"})
               |> json_response(200)

      assert %{"moderator" => false} =
               ctx.conn |> auth(u) |> get(~p"/api/v1/mod/me") |> json_response(200)

      minor = user(age_group: "boy_13_18")

      ca
      |> post(~p"/api/v1/admin/moderators", %{user_id: minor.id, rank: "district_1"})
      |> problem(422)
    end

    test "nominations are approved or declined; staff reverse actions", %{u: u, ca: ca} do
      g = grant(u, "district_2")
      n = Repo.insert!(%Nomination{user_id: u.id, rank: "state", state: u.state, points: 4000})

      assert [%{"id" => nid, "user" => %{"id" => _}}] =
               ca
               |> get(~p"/api/v1/admin/moderator-nominations", %{status: "pending"})
               |> json_response(200)
               |> Map.fetch!("data")

      assert nid == n.id

      assert %{"rank" => "state", "level" => "state", "state" => "Rajasthan"} =
               ca
               |> post(~p"/api/v1/admin/moderator-nominations/#{n.id}/approve")
               |> json_response(200)

      ca |> post(~p"/api/v1/admin/moderator-nominations/#{n.id}/decline") |> problem(409)

      # Staff can undo any action.
      p = post_row(user())
      c = comment(p, p |> Map.get(:user_id) |> then(&Repo.get!(SosBharat.Accounts.User, &1)))
      {:ok, a} = Moderation.remove_comment(Repo.reload!(u), c.id, "x")
      assert %Action{grant_id: gid} = a
      assert gid == g.id

      assert %{"reversed" => true} =
               ca
               |> post(~p"/api/v1/admin/moderation-actions/#{a.id}/reverse")
               |> json_response(200)

      assert [%{"id" => _}] =
               ca
               |> get(~p"/api/v1/admin/moderation-actions", %{user_id: u.id})
               |> json_response(200)
               |> Map.fetch!("data")
    end

    test "needs moderators.manage and a global admin", %{conn: conn, u: u} do
      conn
      |> admin_auth(admin(["users.read"]))
      |> get(~p"/api/v1/admin/moderators")
      |> problem(403)

      a = admin(["moderators.manage"])

      {:ok, a} =
        SosBharat.Admin.update_admin(admin(), a, %{
          "scope" => "area",
          "areas" => [%{"kind" => "state", "state" => "Rajasthan"}]
        })

      conn
      |> admin_auth(a)
      |> post(~p"/api/v1/admin/moderators", %{user_id: u.id, rank: "district_1"})
      |> problem(403, "global_only")
    end
  end
end
