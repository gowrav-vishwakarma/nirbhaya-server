defmodule SosBharat.Moderation do
  @moduledoc """
  Community moderators (docs/moderation.md): ranks and their rights, the range check, the
  actions moderators take from the app, undo, caps and auto-suspension.

  * A community moderator holds one grant (`moderator_grants.user_id`) with a `rank`
    (`district_1 < district_2 < state < national`) and a range (`level` district/state/national).
  * Rights come from the rank's template (`moderation.ranks`), minus the grant's `removed_rights`.
  * A target is in range when its `district_code` (district grant) or `state` (state grant) is
    equal to the grant's. National covers everything. No location search anywhere.
  * Every action is stored in `moderation_actions` and the audit log as `{:user, id}`.
  * Community moderators never use the admin console; admins control them through
    `SosBharat.Moderation.Admin`.
  """
  import Ecto.Query

  alias SosBharat.Accounts.User
  alias SosBharat.{AuditLog, Clock, Notifications, Pagination, Repo, Settings}
  alias SosBharat.Community.{Comment, Post, PostReport}
  alias SosBharat.Moderation.{Action, Grant}

  @ranks ~w(district_1 district_2 state national)
  @rights ~w(reports.review comments.remove posts.hold users.mute actions.reverse moderators.flag)

  @default_ranks %{
    "district_1" => %{
      "rights" => ~w(reports.review comments.remove),
      "mute_hours" => 0,
      "daily_cap" => 30
    },
    "district_2" => %{
      "rights" => ~w(reports.review comments.remove posts.hold users.mute),
      "mute_hours" => 24,
      "daily_cap" => 60
    },
    "state" => %{
      "rights" =>
        ~w(reports.review comments.remove posts.hold users.mute actions.reverse moderators.flag),
      "mute_hours" => 168,
      "daily_cap" => 120
    },
    "national" => %{"rights" => @rights, "mute_hours" => 720, "daily_cap" => 300}
  }

  @default_thresholds %{
    "district_1" => %{"points" => 500, "account_days" => 30, "quiet_days" => 90},
    "district_2" => %{"points" => 3000, "held_days" => 60},
    "state" => %{"points" => 15_000, "held_days" => 90}
  }

  @default_auto_suspend %{"window" => 20, "min_actions" => 5, "rate" => 0.4}

  def ranks, do: @ranks
  def rights_catalogue, do: @rights
  def rank_index(rank), do: Enum.find_index(@ranks, &(&1 == rank)) || -1

  @doc "The level (range kind) a rank normally has."
  def level_of("district_" <> _), do: "district"
  def level_of(rank), do: rank

  # ---------------------------------------------------------------- settings

  def enabled?, do: Settings.get("moderation.enabled", true) != false

  @doc "`moderation.show_badge`: moderators carry a \"moderator\" badge on their user card (default off: anonymous)."
  def show_badge?, do: Settings.get("moderation.show_badge", false) == true

  @doc """
  Whether `user_id` gets the moderator badge: the setting is on and they hold a grant in force.
  Read from a set of moderator ids cached for a minute, so user cards never query per row.
  """
  def badge?(user_id) when is_integer(user_id) do
    show_badge?() and MapSet.member?(badge_ids(), user_id)
  end

  def badge?(_), do: false

  defp badge_ids do
    SosBharat.Cache.fetch(:moderator_badge_ids, :timer.minutes(1), fn ->
      from(g in Grant,
        where: not is_nil(g.user_id) and g.status in ["active", "suspended"]
      )
      |> Repo.all()
      |> Enum.filter(&active?/1)
      |> MapSet.new(& &1.user_id)
    end)
  end

  def auto_promote?, do: Settings.get("moderation.auto_promote", true) != false

  @doc "The rank templates: defaults merged with `moderation.ranks` (unknown rights dropped)."
  def rank_templates do
    stored = Settings.get("moderation.ranks", %{})
    stored = if is_map(stored), do: stored, else: %{}

    Map.new(@default_ranks, fn {rank, default} ->
      over = if is_map(stored[rank]), do: stored[rank], else: %{}

      {rank,
       %{
         "rights" => sanitize_rights(over["rights"], default["rights"]),
         "mute_hours" => int(over["mute_hours"], default["mute_hours"], 0, 24 * 90),
         "daily_cap" => int(over["daily_cap"], default["daily_cap"], 0, 10_000)
       }}
    end)
  end

  def template(rank), do: Map.fetch!(rank_templates(), rank)

  def thresholds do
    stored = Settings.get("moderation.thresholds", %{})
    stored = if is_map(stored), do: stored, else: %{}

    Map.new(@default_thresholds, fn {rank, default} ->
      over = if is_map(stored[rank]), do: stored[rank], else: %{}
      {rank, Map.new(default, fn {k, v} -> {k, int(over[k], v, 0, 10_000_000)} end)}
    end)
  end

  def auto_suspend_settings do
    stored = Settings.get("moderation.auto_suspend", %{})
    stored = if is_map(stored), do: stored, else: %{}

    %{
      "window" => int(stored["window"], @default_auto_suspend["window"], 1, 500),
      "min_actions" => int(stored["min_actions"], @default_auto_suspend["min_actions"], 1, 500),
      "rate" => num(stored["rate"], @default_auto_suspend["rate"])
    }
  end

  defp sanitize_rights(list, default) when is_list(list),
    do: if(Enum.all?(list, &is_binary/1), do: Enum.filter(@rights, &(&1 in list)), else: default)

  defp sanitize_rights(_, default), do: default

  defp int(v, _d, min, max) when is_integer(v) and v >= min and v <= max, do: v
  defp int(_, d, _, _), do: d
  defp num(v, _d) when is_number(v) and v >= 0 and v <= 1, do: v * 1.0
  defp num(_, d), do: d

  # ---------------------------------------------------------------- grants

  @doc "Whether a grant is in force now (a suspension with a past end date has lapsed)."
  def active?(%Grant{status: "active"}), do: true

  def active?(%Grant{status: "suspended", suspended_until: %DateTime{} = t}),
    do: DateTime.compare(t, Clock.now()) != :gt

  def active?(_), do: false

  @doc "The rights a grant gives now: its rank template minus `removed_rights`."
  def rights_of(%Grant{rank: rank, removed_rights: removed}) when rank in @ranks,
    do: template(rank)["rights"] -- (removed || [])

  def rights_of(_), do: []

  def community_grant(%User{id: id}), do: community_grant(id)

  def community_grant(user_id) when is_integer(user_id),
    do: Repo.one(from g in Grant, where: g.user_id == ^user_id)

  @doc "Whether a moderator may open a held post: they hold a grant in force that covers it."
  def sees_held?(%User{} = user, %Post{status: "pending_review"} = p) do
    g = enabled?() && community_grant(user)
    !!g and active?(g) and covers?(g, place_of(p))
  end

  def sees_held?(_, _), do: false

  @doc "Whether `grant` covers a place `{state, district_code}`."
  def covers?(%Grant{level: "national"}, _), do: true
  def covers?(%Grant{level: "state", state: s}, {s, _}) when is_binary(s), do: true

  def covers?(%Grant{level: "district", district_code: c}, {_, c}) when is_integer(c),
    do: true

  def covers?(_, _), do: false

  @doc "`GET /mod/me`: the moderator's grant, rights and today's cap."
  def me(%User{} = user) do
    g = community_grant(user)
    in_force = !!(g && active?(g))
    tpl = if g && g.rank in @ranks, do: template(g.rank)
    used = actions_today(user.id)

    %{
      enabled: enabled?(),
      moderator: !!in_force,
      grant: g && grant_view(g),
      rights: if(in_force, do: rights_of(g), else: []),
      mute_max_hours: if(in_force and tpl, do: tpl["mute_hours"], else: 0),
      cap: %{
        limit: if(tpl, do: tpl["daily_cap"], else: 0),
        used: used,
        left: if(tpl, do: max(tpl["daily_cap"] - used, 0), else: 0)
      }
    }
  end

  def grant_view(%Grant{} = g) do
    %{
      id: g.id,
      rank: g.rank,
      level: g.level,
      label: g.label,
      state: g.state,
      district_code: g.district_code,
      status: if(g.status == "suspended" and active?(g), do: "active", else: g.status),
      suspended_until: g.suspended_until,
      reason: g.reason,
      source: g.source,
      rank_since: g.rank_since,
      rights: rights_of(g),
      removed_rights: g.removed_rights || []
    }
  end

  # ---------------------------------------------------------------- the check

  @doc """
  The moderator's grant if they may use `right` on something at `place` now, else an error:
  moderation off (403 `moderation_disabled`), not a moderator or no such right (403), out of range
  (404, so they don't learn of it), or today's cap used up (429 `daily_cap`).
  """
  def authorize(%User{status: "active"} = user, right, place) do
    g = community_grant(user)

    cond do
      not enabled?() ->
        {:error, {:forbidden, "moderation_disabled", "Community moderation is switched off."}}

      is_nil(g) or not active?(g) ->
        {:error, {:forbidden, "not_moderator", "You are not an active moderator."}}

      right not in rights_of(g) ->
        {:error, :forbidden}

      not covers?(g, place) ->
        {:error, :not_found}

      actions_today(user.id) >= template(g.rank)["daily_cap"] ->
        {:error, {:limit, "daily_cap", "You have reached today's moderation limit."}}

      true ->
        {:ok, g}
    end
  end

  def authorize(_user, _right, _place), do: {:error, :forbidden}

  defp actions_today(user_id) do
    from_t = Clock.ist_day_start_utc(Clock.today_ist())

    Repo.one(
      from a in Action,
        where:
          a.user_id == ^user_id and a.inserted_at >= ^from_t and a.action != "flag_moderator",
        select: count(a.id)
    )
  end

  defp place_of(%Post{} = p), do: {p.state, p.district_code}
  defp place_of(%User{} = u), do: {u.state, u.district_code}
  defp place_of(%Action{} = a), do: {a.state, a.district_code}
  defp place_of(%Grant{} = g), do: {g.state, g.district_code}

  # ---------------------------------------------------------------- reports

  @doc """
  Open, not escalated reports in the moderator's range (not on their own posts). Reports of a post
  that is already held or gone wait: there is nothing left to do, and undoing the hold brings them back.
  """
  def list_reports(%User{} = user, params) do
    with {:ok, g} <- authorize_list(user, "reports.review") do
      posts =
        from(p in Post,
          where: p.user_id != ^user.id and p.status in ["active", "closed"],
          select: p.id
        )
        |> in_range(g)

      from(r in PostReport,
        where: r.status == "open" and is_nil(r.escalated_at) and r.post_id in subquery(posts),
        preload: [post: :user, reporter: []]
      )
      |> Pagination.by_id_desc(params)
    end
  end

  # Listing doesn't use up the cap.
  defp authorize_list(user, right) do
    case authorize(user, right, :any) do
      {:error, :not_found} -> {:ok, community_grant(user)}
      {:error, {:limit, _, _}} -> {:ok, community_grant(user)}
      other -> other
    end
  end

  defp in_range(q, %Grant{level: "national"}), do: q
  defp in_range(q, %Grant{level: "state", state: s}), do: where(q, [x], x.state == ^s)

  defp in_range(q, %Grant{level: "district", district_code: c}),
    do: where(q, [x], x.district_code == ^c)

  @doc "`dismiss` or `escalate` (reports.review), or `hold_post` (posts.hold)."
  def resolve_report(%User{} = user, report_id, action, reason)
      when action in ["dismiss", "escalate", "hold_post"] do
    with {:ok, r} <- open_report(report_id),
         :ok <- not_own(user, r.post.user_id),
         right = if(action == "hold_post", do: "posts.hold", else: "reports.review"),
         {:ok, g} <- authorize(user, right, place_of(r.post)) do
      Repo.transaction(fn -> do_resolve(user, g, r, action, reason) end)
    end
  end

  def resolve_report(_u, _id, _a, _r),
    do: {:error, {:validation, %{action: ["must be dismiss, escalate or hold_post"]}}}

  defp open_report(id) do
    case Repo.get(PostReport, id) |> Repo.preload(:post) do
      %PostReport{status: "open", escalated_at: nil} = r ->
        {:ok, r}

      %PostReport{} ->
        {:error, {:conflict, "already_resolved", "This report is already handled."}}

      nil ->
        {:error, :not_found}
    end
  end

  defp do_resolve(user, g, r, "escalate", reason) do
    r
    |> Ecto.Changeset.change(escalated_at: Clock.now(), escalated_by_user_id: user.id)
    |> Repo.update!()

    log!(user, g, "escalate_report", r.post, {"post_report", r.id}, reason, %{post_id: r.post_id})
  end

  defp do_resolve(user, g, r, action, reason) do
    resolution = if action == "dismiss", do: "dismiss", else: "hold_post"

    r
    |> Ecto.Changeset.change(
      status: "resolved",
      resolution: resolution,
      resolved_by_user_id: user.id,
      resolved_at: Clock.now()
    )
    |> Repo.update!()

    if action == "hold_post" do
      held = hold!(r.post)

      log!(user, g, "hold_post", r.post, {"post", r.post_id}, reason, %{
        report_id: r.id,
        previous_status: held
      })
    else
      log!(user, g, "dismiss_report", r.post, {"post_report", r.id}, reason, %{post_id: r.post_id})
    end
  end

  # ---------------------------------------------------------------- comments and posts

  def remove_comment(%User{} = user, comment_id, reason) do
    with %Comment{status: "active"} = c <- Repo.get(Comment, comment_id) || {:error, :not_found},
         post = Repo.get!(Post, c.post_id),
         :ok <- not_own(user, c.user_id),
         {:ok, g} <- authorize(user, "comments.remove", place_of(post)) do
      Repo.transaction(fn ->
        set_comment!(c, "hidden", -1)
        log!(user, g, "remove_comment", post, {"comment", c.id}, reason, %{post_id: post.id})
      end)
    else
      %Comment{} -> {:error, :not_found}
      other -> other
    end
  end

  defp set_comment!(c, status, delta) do
    c = c |> Ecto.Changeset.change(status: status) |> Repo.update!()
    from(p in Post, where: p.id == ^c.post_id) |> Repo.update_all(inc: [comments_count: delta])

    if c.parent_id,
      do:
        from(p in Comment, where: p.id == ^c.parent_id)
        |> Repo.update_all(inc: [replies_count: delta])

    c
  end

  def hold_post(%User{} = user, post_id, reason) do
    with %Post{status: "active"} = p <- Repo.get(Post, post_id) || {:error, :not_found},
         :ok <- not_own(user, p.user_id),
         {:ok, g} <- authorize(user, "posts.hold", place_of(p)) do
      Repo.transaction(fn ->
        prev = hold!(p)
        log!(user, g, "hold_post", p, {"post", p.id}, reason, %{previous_status: prev})
      end)
    else
      %Post{} -> {:error, {:conflict, "not_active", "This post is not active."}}
      other -> other
    end
  end

  defp hold!(%Post{status: status} = p) do
    if status in ["active", "closed"],
      do: p |> Ecto.Changeset.change(status: "pending_review") |> Repo.update!()

    status
  end

  # ---------------------------------------------------------------- users

  @doc "Stops a user posting and commenting for `hours` (≤ the rank's `mute_hours`)."
  def mute_user(%User{} = user, target_id, hours, reason) do
    with %User{} = t <- Repo.get(User, target_id) || {:error, :not_found},
         :ok <- not_own(user, t.id),
         {:ok, g} <- authorize(user, "users.mute", place_of(t)),
         :ok <- valid_hours(hours, template(g.rank)["mute_hours"]),
         :ok <- outranks(g, t) do
      until = DateTime.add(Clock.now(), hours * 3600, :second)

      fn ->
        prev = t.muted_until
        t |> Ecto.Changeset.change(muted_until: until) |> Repo.update!()

        a =
          log!(user, g, "mute_user", t, {"user", t.id}, reason, %{
            hours: hours,
            until: until,
            previous_until: prev
          })

        Notifications.push(
          t.id,
          "Posting paused",
          "You can't post or comment until #{fmt(until)}.",
          %{
            "type" => "moderation",
            "route" => "/community"
          }
        )

        a
      end
      |> Repo.transaction()
      |> tell(t.id)
    end
  end

  @doc """
  Tells a user's open app to read `GET /me` and `GET /mod/me` again (`account_update`): their
  posting was paused or allowed, or their moderator grant changed. Call it after the commit;
  returns `result`.
  """
  def tell(result \\ :ok, user_id)

  def tell({:error, _} = error, _user_id), do: error

  def tell(result, user_id) do
    Notifications.broadcast(user_id, "account_update", %{})
    result
  end

  defp valid_hours(h, max) when is_integer(h) and h >= 1 and h <= max, do: :ok

  defp valid_hours(_, max),
    do: {:error, {:validation, %{hours: ["must be between 1 and #{max}"]}}}

  # A moderator can't act against a moderator of the same or a higher rank.
  defp outranks(%Grant{rank: mine}, %User{} = t) do
    case community_grant(t) do
      %Grant{rank: theirs} = tg ->
        if active?(tg) and rank_index(theirs) >= rank_index(mine),
          do: {:error, {:forbidden, "outranked", "You can't act against this moderator."}},
          else: :ok

      nil ->
        :ok
    end
  end

  defp fmt(dt), do: dt |> DateTime.add(19_800, :second) |> Calendar.strftime("%d %b %H:%M IST")

  @doc "Muted users can read but not post, comment or like (Policy `:contribute`)."
  def muted?(%User{muted_until: %DateTime{} = t}), do: DateTime.compare(t, Clock.now()) == :gt
  def muted?(_), do: false

  # ---------------------------------------------------------------- flags

  @doc "Flags a lower-rank moderator in range for misuse; admins review flags."
  def flag_moderator(%User{} = user, grant_id, reason) do
    with %Grant{user_id: uid} = tg when not is_nil(uid) <-
           Repo.get(Grant, grant_id) || {:error, :not_found},
         :ok <- not_own(user, uid),
         {:ok, g} <- authorize(user, "moderators.flag", place_of(tg)),
         true <- rank_index(tg.rank) < rank_index(g.rank) || {:error, :forbidden},
         :ok <- reason_given(reason) do
      a = log!(user, g, "flag_moderator", tg, {"grant", tg.id}, reason, %{user_id: uid})
      {:ok, a}
    else
      %Grant{} -> {:error, :not_found}
      other -> other
    end
  end

  defp reason_given(r) when is_binary(r),
    do: if(String.trim(r) != "", do: :ok, else: reason_error())

  defp reason_given(_), do: reason_error()
  defp reason_error, do: {:error, {:validation, %{reason: ["can't be blank"]}}}

  # ---------------------------------------------------------------- the log

  defp log!(user, %Grant{} = g, action, target, {type, id}, reason, meta) do
    {state, code} = place_of(target)

    a =
      Repo.insert!(%Action{
        grant_id: g.id,
        user_id: user.id,
        rank: g.rank,
        action: action,
        target_type: type,
        target_id: id,
        state: state,
        district_code: code,
        reason: reason && String.slice(String.trim(to_string(reason)), 0, 500),
        meta: meta
      })

    AuditLog.record({:user, user.id}, "moderation." <> action, {type, id}, %{
      action_id: a.id,
      rank: g.rank,
      reason: a.reason
    })

    a
  end

  defp not_own(%User{id: id}, id),
    do: {:error, {:forbidden, "own_content", "You can't moderate your own content."}}

  defp not_own(_, _), do: :ok

  @doc """
  Actions a moderator can see: their own (`mine`), or in their range by lower ranks
  (`reviewable`, needs actions.reverse).
  """
  def list_actions(%User{} = user, %{"view" => "reviewable"} = params) do
    with {:ok, g} <- authorize_list(user, "actions.reverse") do
      lower = Enum.take_while(@ranks, &(&1 != g.rank))

      from(a in Action,
        where: a.rank in ^lower and a.user_id != ^user.id and is_nil(a.reversed_at),
        where: a.action != "flag_moderator",
        preload: [:user]
      )
      |> in_range(g)
      |> Pagination.by_id_desc(params)
    end
  end

  def list_actions(%User{} = user, params),
    do:
      from(a in Action, where: a.user_id == ^user.id, preload: [:user])
      |> Pagination.by_id_desc(params)

  # ---------------------------------------------------------------- undo

  @doc """
  Reverses an action: by a moderator with actions.reverse whose rank is above the action's and
  whose range covers it, or by staff (`{:admin, admin}`). Then checks the original moderator's
  reversal rate (auto-suspension).
  """
  def reverse(actor, action_id, reason) do
    with %Action{reversed_at: nil} = a <- Repo.get(Action, action_id) || {:error, :not_found},
         true <-
           a.action != "flag_moderator" ||
             {:error, {:conflict, "not_reversible", "Flags can't be reversed."}},
         :ok <- may_reverse(actor, a) do
      result =
        Repo.transaction(fn ->
          undo!(a)

          {by_user, by_admin, audit_actor} =
            case actor do
              {:admin, admin} -> {nil, admin.id, {:admin, admin.id}}
              %User{id: id} -> {id, nil, {:user, id}}
            end

          a =
            a
            |> Ecto.Changeset.change(
              reversed_at: Clock.now(),
              reversed_by_user_id: by_user,
              reversed_by_admin_id: by_admin,
              reverse_reason: reason && String.slice(to_string(reason), 0, 500)
            )
            |> Repo.update!()

          AuditLog.record(audit_actor, "moderation.reversed", {:moderation_action, a.id}, %{
            action: a.action,
            moderator_id: a.user_id
          })

          a
        end)

      with {:ok, a} <- result do
        if a.user_id, do: maybe_auto_suspend(a.user_id)
        if a.action == "mute_user", do: tell(a.target_id)
        {:ok, a}
      end
    else
      %Action{} -> {:error, {:conflict, "already_reversed", "This action is already reversed."}}
      other -> other
    end
  end

  defp may_reverse({:admin, _}, _a), do: :ok

  defp may_reverse(%User{id: id}, %Action{user_id: id}),
    do:
      {:error,
       {:forbidden, "own_action", "Ask a higher rank or staff to reverse your own action."}}

  defp may_reverse(%User{} = user, %Action{} = a) do
    with {:ok, g} <- authorize(user, "actions.reverse", place_of(a)) do
      if rank_index(a.rank) < rank_index(g.rank), do: :ok, else: {:error, :forbidden}
    end
  end

  defp undo!(%Action{action: "remove_comment", target_id: id}) do
    case Repo.get(Comment, id) do
      %Comment{status: "hidden"} = c -> set_comment!(c, "active", 1)
      _ -> nil
    end
  end

  defp undo!(%Action{action: "hold_post", target_id: id, meta: meta}) do
    prev = meta["previous_status"] || meta[:previous_status] || "active"

    from(p in Post, where: p.id == ^id and p.status == "pending_review")
    |> Repo.update_all(set: [status: prev])

    case meta["report_id"] || meta[:report_id] do
      nil -> nil
      rid -> reopen_report!(rid)
    end
  end

  defp undo!(%Action{action: "dismiss_report", target_id: id}), do: reopen_report!(id)

  defp undo!(%Action{action: "escalate_report", target_id: id}) do
    from(r in PostReport, where: r.id == ^id)
    |> Repo.update_all(set: [escalated_at: nil, escalated_by_user_id: nil])
  end

  defp undo!(%Action{action: "mute_user", target_id: id, meta: meta}) do
    prev =
      case meta["previous_until"] || meta[:previous_until] do
        s when is_binary(s) ->
          case DateTime.from_iso8601(s) do
            {:ok, t, _} -> t
            _ -> nil
          end

        %DateTime{} = t ->
          t

        _ ->
          nil
      end

    from(u in User, where: u.id == ^id) |> Repo.update_all(set: [muted_until: prev])
  end

  defp reopen_report!(id) do
    from(r in PostReport, where: r.id == ^id)
    |> Repo.update_all(
      set: [status: "open", resolution: nil, resolved_at: nil, resolved_by_user_id: nil]
    )
  end

  # ---------------------------------------------------------------- auto-suspension

  @doc """
  Suspends a moderator whose recent actions are reversed too often: of the last `window` actions,
  at least `min_actions`, and more than `rate` of them reversed (`moderation.auto_suspend`).
  """
  def maybe_auto_suspend(user_id) do
    %{"window" => w, "min_actions" => min, "rate" => rate} = auto_suspend_settings()

    reversed =
      Repo.all(
        from a in Action,
          where: a.user_id == ^user_id and a.action != "flag_moderator",
          order_by: [desc: a.id],
          limit: ^w,
          select: not is_nil(a.reversed_at)
      )

    n = length(reversed)
    r = Enum.count(reversed, & &1)

    with true <- n >= min and r / n > rate,
         %Grant{status: "active"} = g <- community_grant(user_id) do
      g
      |> Ecto.Changeset.change(
        status: "suspended",
        suspended_until: nil,
        reason: "auto: #{r} of the last #{n} actions were reversed"
      )
      |> Repo.update!()

      AuditLog.record(:system, "moderator.auto_suspended", {:grant, g.id}, %{reversed: r, of: n})

      Notifications.push(
        user_id,
        "Moderation paused",
        "Your moderator rights are paused for review.",
        %{
          "type" => "moderation",
          "route" => "/moderate"
        }
      )

      tell(:suspended, user_id)
    else
      _ -> :ok
    end
  end

  @doc "Reversed share of a moderator's actions (nil with fewer than `min` actions)."
  def reversal_rate(user_id, min \\ 5) do
    {n, r} =
      Repo.one(
        from a in Action,
          where: a.user_id == ^user_id and a.action != "flag_moderator",
          select: {count(a.id), count(a.reversed_at)}
      )

    if n >= min, do: r / n, else: nil
  end

  @doc "A user moved district/state: their community grant is suspended until an admin re-approves."
  def on_place_changed(%User{} = before, %User{} = after_) do
    if before.district_code != after_.district_code or before.state != after_.state do
      from(g in Grant, where: g.user_id == ^after_.id and g.status == "active")
      |> Repo.update_all(set: [status: "suspended", suspended_until: nil, reason: "moved"])

      tell(after_.id)
    end

    :ok
  end
end
