defmodule SosBharat.Moderation.Admin do
  @moduledoc """
  Staff controls over community moderators (docs/moderation.md §4–5), used by the admin console
  only: list, appoint, suspend, restrict, demote, narrow, revoke, re-apply templates, block
  promotion, and decide nominations. Every change is audit-logged with a reason and the holder
  is notified.
  """
  import Ecto.Query

  alias SosBharat.Accounts.User
  alias SosBharat.{AuditLog, Clock, Notifications, Pagination, Repo}
  alias SosBharat.Geo.Districts
  alias SosBharat.Moderation
  alias SosBharat.Moderation.{Action, Grant, Nomination}

  # ---------------------------------------------------------------- list

  @doc "Community grants with their holder; filters: rank, status, source, state, q (name/phone)."
  def list(params) do
    q =
      from(g in Grant,
        where: not is_nil(g.user_id),
        join: u in assoc(g, :user),
        preload: [user: u]
      )

    q = if r = blank(params["rank"]), do: where(q, [g], g.rank == ^r), else: q
    q = if s = blank(params["status"]), do: where(q, [g], g.status == ^s), else: q
    q = if s = blank(params["source"]), do: where(q, [g], g.source == ^s), else: q
    q = if s = blank(params["state"]), do: where(q, [g], g.state == ^s), else: q

    q =
      if t = blank(params["q"]) do
        like = "%" <> String.replace(t, ~w(% _ \\), &("\\" <> &1)) <> "%"
        where(q, [_g, u], ilike(u.name, ^like) or u.phone == ^t or u.sos_id == ^String.upcase(t))
      else
        q
      end

    with {:ok, rows, next} <- Pagination.by_id_desc(q, params) do
      {:ok, Enum.map(rows, &with_stats/1), next}
    end
  end

  def get(id) do
    case Repo.get(Grant, id) |> Repo.preload(:user) do
      %Grant{user_id: uid} = g when not is_nil(uid) -> {:ok, with_stats(g)}
      _ -> {:error, :not_found}
    end
  end

  defp with_stats(%Grant{} = g) do
    since = DateTime.add(Clock.now(), -30 * 86_400, :second)

    {n, r} =
      Repo.one(
        from a in Action,
          where:
            a.user_id == ^g.user_id and a.inserted_at >= ^since and a.action != "flag_moderator",
          select: {count(a.id), count(a.reversed_at)}
      )

    flags =
      Repo.one(
        from a in Action,
          where:
            a.action == "flag_moderator" and a.target_type == "grant" and a.target_id == ^g.id,
          select: count(a.id)
      )

    %{grant: g, actions_30d: n, reversed_30d: r, flags: flags}
  end

  @doc "A moderator's actions (or everyone's with `user_id` absent), newest first."
  def list_actions(params) do
    q = from(a in Action, preload: [:user])
    q = if id = int(params["user_id"]), do: where(q, [a], a.user_id == ^id), else: q
    q = if id = int(params["grant_id"]), do: where(q, [a], a.grant_id == ^id), else: q
    q = if a = blank(params["action"]), do: where(q, [x], x.action == ^a), else: q
    Pagination.by_id_desc(q, params)
  end

  # ---------------------------------------------------------------- appoint

  @doc """
  Appoints (or re-ranks) a user: `rank` and optionally `state` / `district_code` (default: the
  user's profile). National is only ever appointed here.
  """
  def appoint(admin, params) do
    rank = params["rank"]

    with %User{} = u <-
           (int(params["user_id"]) && Repo.get(User, int(params["user_id"]))) ||
             {:error, :not_found},
         :ok <- valid_rank(rank, Moderation.ranks()),
         :ok <- adult(u),
         {:ok, range} <- range_for(rank, u, params) do
      existing = Moderation.community_grant(u)

      attrs =
        Map.merge(range, %{
          rank: rank,
          rank_since: Clock.now(),
          rights: Moderation.template(rank)["rights"],
          removed_rights: [],
          source: "appointed",
          status: "active",
          suspended_until: nil,
          reason: blank(params["reason"]),
          granted_by_admin_id: admin.id
        })

      g =
        (existing || %Grant{user_id: u.id})
        |> Ecto.Changeset.change(attrs)
        |> Repo.insert_or_update!()

      audit(admin, "moderator.appointed", g, %{rank: rank, label: g.label, reason: attrs.reason})

      notify(
        u.id,
        "You are a moderator",
        "You can now moderate #{g.label}. Open Moderate in the app."
      )

      Moderation.tell(u.id)

      get(g.id)
    end
  end

  defp valid_rank(r, allowed),
    do: if(r in allowed, do: :ok, else: {:error, {:validation, %{rank: ["is invalid"]}}})

  # Moderators must be adults.
  defp adult(%User{age_group: g}) when g in ~w(under_13 girl_13_18 boy_13_18),
    do: {:error, {:unprocessable, "not_adult", "Moderators must be 18 or older."}}

  defp adult(%User{status: "active"}), do: :ok
  defp adult(_), do: {:error, {:unprocessable, "not_active", "This account is not active."}}

  defp range_for("national", _u, _p),
    do: {:ok, %{level: "national", state: nil, district_code: nil, label: "India"}}

  defp range_for("state", u, p) do
    state = User.canonical_state(p["state"] || u.state)

    if state,
      do: {:ok, %{level: "state", state: state, district_code: nil, label: state}},
      else: {:error, {:validation, %{state: ["is required"]}}}
  end

  defp range_for(_district_rank, u, p) do
    code = int(p["district_code"]) || u.district_code

    case code && Districts.by_code(code) do
      %{code: c, state: s, name: n} ->
        {:ok, %{level: "district", state: s, district_code: c, label: "#{n}, #{s}"}}

      _ ->
        {:error, {:validation, %{district_code: ["is required (the user has no district)"]}}}
    end
  end

  # ---------------------------------------------------------------- controls

  @doc """
  `action`: suspend (`until`?, `reason`), unsuspend, revoke (`reason`), restrict
  (`removed_rights`), demote (`rank`, lower), narrow (`district_code` inside a state grant),
  reapply (the rank's current template). A reason is required for suspend, revoke and demote.
  """
  def update(admin, id, %{"action" => action} = params) do
    with {:ok, %{grant: g}} <- get(id),
         {:ok, attrs, meta} <- control(action, g, params) do
      g = g |> Ecto.Changeset.change(attrs) |> Repo.update!()
      audit(admin, "moderator." <> action, g, Map.put(meta, :reason, blank(params["reason"])))
      notify_change(g, action)
      Moderation.tell(g.user_id)
      get(g.id)
    end
  end

  def update(_admin, _id, _),
    do: {:error, {:validation, %{action: ["is required"]}}}

  defp control("suspend", _g, p) do
    with :ok <- need_reason(p),
         {:ok, until} <- until(p["until"]) do
      {:ok, %{status: "suspended", suspended_until: until, reason: p["reason"]}, %{until: until}}
    end
  end

  defp control("unsuspend", %Grant{status: "suspended"}, _p),
    do: {:ok, %{status: "active", suspended_until: nil, reason: nil}, %{}}

  defp control("unsuspend", _g, _p),
    do: {:error, {:conflict, "not_suspended", "This moderator is not suspended."}}

  defp control("revoke", _g, p) do
    with :ok <- need_reason(p),
         do: {:ok, %{status: "revoked", suspended_until: nil, reason: p["reason"]}, %{}}
  end

  defp control("restrict", _g, %{"removed_rights" => list}) when is_list(list) do
    if Enum.all?(list, &(&1 in Moderation.rights_catalogue())),
      do: {:ok, %{removed_rights: Enum.uniq(list)}, %{removed_rights: list}},
      else: {:error, {:validation, %{removed_rights: ["has an unknown right"]}}}
  end

  defp control("demote", g, %{"rank" => rank} = p) do
    lower = Enum.take_while(Moderation.ranks(), &(&1 != g.rank))

    with :ok <- need_reason(p),
         :ok <- valid_rank(rank, lower),
         {:ok, range} <- demoted_range(g, rank) do
      {:ok,
       Map.merge(range, %{
         rank: rank,
         rank_since: Clock.now(),
         rights: Moderation.template(rank)["rights"]
       }), %{from: g.rank, to: rank}}
    end
  end

  defp control("narrow", %Grant{level: "state", state: s}, %{"district_code" => code}) do
    case is_integer(code) && Districts.by_code(code) do
      %{state: ^s, name: n} ->
        {:ok, %{level: "district", district_code: code, label: "#{n}, #{s}"},
         %{district_code: code}}

      _ ->
        {:error, {:validation, %{district_code: ["must be a district of #{s}"]}}}
    end
  end

  defp control("narrow", _g, _p),
    do:
      {:error,
       {:unprocessable, "not_state_grant", "Only a state range can be narrowed to a district."}}

  defp control("reapply", %Grant{rank: rank}, _p),
    do: {:ok, %{rights: Moderation.template(rank)["rights"], removed_rights: []}, %{}}

  defp control(_, _g, _p),
    do: {:error, {:validation, %{action: ["is invalid"]}}}

  # Demoted below state: back to the holder's own district.
  defp demoted_range(%Grant{level: "district"}, _rank), do: {:ok, %{}}

  defp demoted_range(%Grant{user_id: uid}, rank) do
    u = Repo.get!(User, uid)
    range_for(rank, u, %{})
  end

  defp need_reason(p) do
    if is_binary(p["reason"]) and String.trim(p["reason"]) != "",
      do: :ok,
      else: {:error, {:validation, %{reason: ["can't be blank"]}}}
  end

  defp until(nil), do: {:ok, nil}

  defp until(s) when is_binary(s) do
    case DateTime.from_iso8601(s) do
      {:ok, t, _} ->
        if DateTime.compare(t, Clock.now()) == :gt,
          do: {:ok, t},
          else: {:error, {:validation, %{until: ["must be in the future"]}}}

      _ ->
        {:error, {:validation, %{until: ["is not a valid time"]}}}
    end
  end

  defp until(_), do: {:error, {:validation, %{until: ["is not a valid time"]}}}

  @doc "Re-applies the current template of `rank` to every grant of that rank."
  def reapply_rank(admin, rank) do
    with :ok <- valid_rank(rank, Moderation.ranks()) do
      {n, _} =
        from(g in Grant, where: g.rank == ^rank and not is_nil(g.user_id))
        |> Repo.update_all(set: [rights: Moderation.template(rank)["rights"], removed_rights: []])

      AuditLog.record({:admin, admin.id}, "moderator.rank_reapplied", nil, %{rank: rank, count: n})

      {:ok, %{rank: rank, updated: n}}
    end
  end

  @doc "Stops (or allows again) automatic promotion and nominations for a user."
  def block_promotion(admin, user_id, blocked) when is_boolean(blocked) do
    case Repo.get(User, user_id) do
      %User{} = u ->
        u = u |> Ecto.Changeset.change(mod_promotion_blocked: blocked) |> Repo.update!()

        AuditLog.record({:admin, admin.id}, "moderator.promotion_blocked", {:user, u.id}, %{
          blocked: blocked
        })

        {:ok, %{user_id: u.id, blocked: blocked}}

      nil ->
        {:error, :not_found}
    end
  end

  def block_promotion(_a, _u, _),
    do: {:error, {:validation, %{blocked: ["must be true or false"]}}}

  # ---------------------------------------------------------------- nominations

  def list_nominations(params) do
    q = from(n in Nomination, preload: [:user])
    q = if s = blank(params["status"]), do: where(q, [n], n.status == ^s), else: q
    Pagination.by_id_desc(q, params)
  end

  def approve(admin, id, params \\ %{}) do
    with {:ok, n} <- pending(id),
         %Grant{} = g <-
           Moderation.community_grant(n.user_id) ||
             {:error, {:conflict, "no_grant", "The user no longer holds a moderator rank."}},
         {:ok, range} <-
           range_for(n.rank, Repo.get!(User, n.user_id), %{
             "state" => n.state,
             "district_code" => g.district_code
           }) do
      fn ->
        g =
          g
          |> Ecto.Changeset.change(
            Map.merge(range, %{
              rank: n.rank,
              rank_since: Clock.now(),
              rights: Moderation.template(n.rank)["rights"],
              granted_by_admin_id: admin.id
            })
          )
          |> Repo.update!()

        decide!(admin, n, "approved", params["note"])
        audit(admin, "moderator.promoted", g, %{rank: n.rank, nomination_id: n.id})

        notify(
          n.user_id,
          "Promoted",
          "You are now a #{rank_name(n.rank)} moderator for #{g.label}."
        )

        g
      end
      |> Repo.transaction()
      |> Moderation.tell(n.user_id)
    end
  end

  def decline(admin, id, params \\ %{}) do
    with {:ok, n} <- pending(id) do
      n = decide!(admin, n, "declined", params["note"])

      AuditLog.record(
        {:admin, admin.id},
        "moderator.nomination_declined",
        {:moderator_nomination, n.id},
        %{
          note: n.note
        }
      )

      {:ok, n}
    end
  end

  defp pending(id) do
    case int(id) && Repo.get(Nomination, int(id)) do
      %Nomination{status: "pending"} = n ->
        {:ok, n}

      %Nomination{} ->
        {:error, {:conflict, "already_decided", "This nomination is already decided."}}

      _ ->
        {:error, :not_found}
    end
  end

  defp decide!(admin, n, status, note) do
    n
    |> Ecto.Changeset.change(
      status: status,
      note: blank(note),
      decided_by_admin_id: admin.id,
      decided_at: Clock.now()
    )
    |> Repo.update!()
  end

  # ---------------------------------------------------------------- helpers

  def rank_name("district_1"), do: "district"
  def rank_name("district_2"), do: "senior district"
  def rank_name(r), do: r

  defp notify_change(%Grant{user_id: uid, label: label}, action) do
    {title, body} =
      case action do
        "suspend" -> {"Moderation paused", "Your moderator rights are paused."}
        "unsuspend" -> {"Moderation resumed", "Your moderator rights are back."}
        "revoke" -> {"Moderator rank removed", "You are no longer a moderator."}
        "restrict" -> {"Moderator rights changed", "Some of your moderator rights were changed."}
        "demote" -> {"Moderator rank changed", "Your moderator rank was lowered."}
        "narrow" -> {"Moderator range changed", "You now moderate #{label}."}
        _ -> {"Moderator rights updated", "Your moderator rights were updated."}
      end

    notify(uid, title, body)
  end

  defp notify(user_id, title, body),
    do:
      Notifications.push(user_id, title, body, %{"type" => "moderation", "route" => "/moderate"})

  # Every admin change to a grant is audited here, so the badge cache is refreshed here too.
  defp audit(admin, action, %Grant{} = g, meta) do
    SosBharat.Cache.delete(:moderator_badge_ids)

    AuditLog.record(
      {:admin, admin.id},
      action,
      {:grant, g.id},
      Map.put(meta, :user_id, g.user_id)
    )
  end

  defp blank(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: String.trim(v))
  defp blank(_), do: nil

  defp int(v) when is_integer(v), do: v

  defp int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp int(_), do: nil
end
