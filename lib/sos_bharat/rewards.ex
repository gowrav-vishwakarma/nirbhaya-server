defmodule SosBharat.Rewards do
  @moduledoc """
  Points (rules with frequency caps), the leaderboard (legacy §4.9 scoring with the caps
  fixed), certificate data and suggestions.
  """
  import Ecto.Query
  alias SosBharat.{Cache, Clock, Repo}
  alias SosBharat.Accounts.User
  alias SosBharat.Rewards.{PointEvent, PointRule, Suggestion}

  # ------------------------------------------------------------------ points

  def list_rules, do: Repo.all(from r in PointRule, order_by: r.action)

  def get_rule(id), do: Repo.get(PointRule, id)

  def upsert_rule(%PointRule{} = rule, attrs) do
    result = rule |> PointRule.changeset(attrs) |> Repo.insert_or_update()
    Cache.clear()
    result
  end

  defp rule(action) do
    Cache.fetch({:point_rule, action}, :timer.minutes(1), fn ->
      Repo.one(from r in PointRule, where: r.action == ^action and r.active)
    end)
  end

  @doc """
  Awards the points of the `action` rule to `user_id`, respecting the rule's frequency.
  `ref` is `{type, id}` of the object that earned the points. Returns the points awarded (0 if
  capped, inactive or no rule).
  """
  def award(user_id, action, ref \\ nil) do
    case rule(action) do
      %PointRule{points: points} = rule when points != 0 ->
        day = Clock.today_ist()
        {ref_type, ref_id} = ref || {nil, nil}

        row = %{
          user_id: user_id,
          action: action,
          points: points,
          ref_type: ref_type,
          ref_id: ref_id,
          day: day,
          period: period(rule.frequency, day, ref),
          inserted_at: Clock.now()
        }

        {inserted, _} = Repo.insert_all(PointEvent, [row], on_conflict: :nothing)

        if inserted == 1 do
          from(u in User, where: u.id == ^user_id) |> Repo.update_all(inc: [points: points])
          points
        else
          0
        end

      _ ->
        0
    end
  end

  defp period("once", _day, _ref), do: "once"
  defp period("daily", day, _ref), do: Date.to_iso8601(day)

  defp period("weekly", day, _ref) do
    {year, week} = :calendar.iso_week_number(Date.to_erl(day))
    "#{year}-W#{String.pad_leading(to_string(week), 2, "0")}"
  end

  defp period("monthly", day, _ref), do: Calendar.strftime(day, "%Y-%m")
  defp period("always", _day, {type, id}), do: "ref:#{type}:#{id}"
  defp period("always", _day, nil), do: nil

  def my_points(%User{id: id, points: total}) do
    recent =
      Repo.all(from e in PointEvent, where: e.user_id == ^id, order_by: [desc: e.id], limit: 50)

    %{total: total, recent: recent}
  end

  # ------------------------------------------------------------------ leaderboard

  @doc """
  Top 100 plus the caller's own row. Score: +10 per referred user, +100 per volunteer place of
  a referred user, +50 per own volunteer place, +10 per active day in the last 30 (max 200),
  +5 per active day of referred users in the last 30 (max 200 in total).
  """
  def leaderboard(%User{} = me, params) do
    with {:ok, scope} <- scope(me, params) do
      case scope do
        # Depends on the caller's point: cached per caller.
        {"nearby", _, _, _, _} ->
          key = {:leaderboard, me.id, scope}
          {:ok, Cache.fetch(key, :timer.minutes(5), fn -> run_leaderboard(me.id, scope) end)}

        _ ->
          {:ok, shared_leaderboard(me, scope)}
      end
    end
  end

  @ttl :timer.minutes(5)
  @leaderboard_cols ~w(id name avatar_key city sos_id show_full_name is_ambassador score rank
    referrals referral_places own_places active_days referral_active_days)a

  @me_cols ~w(score rank referrals referral_places own_places active_days referral_active_days)a

  # country/city/state: one ranking per scope shared by everyone for 5 minutes. The top 100
  # is one cache entry; every ranked user's numbers are one small entry each, so a lookup
  # copies a few integers, not the whole ranking.
  # sobelow_skip ["SQL.Query"]
  defp shared_leaderboard(me, scope) do
    case Cache.get({:leaderboard, scope}) do
      {:ok, top} ->
        me_row =
          case Cache.get({:leaderboard_me, scope, me.id}) do
            {:ok, nums} -> me_row(me, nums)
            :miss -> nil
          end

        %{top: top, me: me_row}

      :miss ->
        {sql, params} = leaderboard_query(me.id, scope, :all)
        %{rows: rows} = Repo.query!(sql, params)
        rows = Enum.map(rows, fn r -> @leaderboard_cols |> Enum.zip(r) |> Map.new() end)
        top = Enum.take(rows, 100)

        Cache.put_many(
          [
            {{:leaderboard, scope}, top}
            | Enum.map(rows, &{{:leaderboard_me, scope, &1.id}, Map.take(&1, @me_cols)})
          ],
          @ttl
        )

        %{top: top, me: Enum.find(rows, &(&1.id == me.id))}
    end
  end

  defp me_row(%User{} = u, nums) do
    Map.merge(nums, %{
      id: u.id,
      name: u.name,
      avatar_key: u.avatar_key,
      city: u.city,
      sos_id: u.sos_id,
      show_full_name: u.show_full_name,
      is_ambassador: u.is_ambassador
    })
  end

  # {scope, text_arg, lng, lat, radius_m}
  defp scope(me, params) do
    case params["scope"] || "country" do
      "country" ->
        {:ok, {"country", nil, nil, nil, nil}}

      s when s in ["city", "state"] ->
        value = params[s] || if(s == "city", do: me.city, else: me.state)

        if is_binary(value) and value != "",
          do: {:ok, {s, value, nil, nil, nil}},
          else: {:error, {:validation, %{s => ["is required for scope=#{s}"]}}}

      "nearby" ->
        radius =
          case Integer.parse(to_string(params["radius_m"] || "5000")) do
            {r, ""} -> r |> max(100) |> min(50_000)
            _ -> 5000
          end

        case SosBharat.Geo.parse(params) do
          {:ok, %Geo.Point{coordinates: {lng, lat}}} ->
            {:ok, {"nearby", nil, lng, lat, radius * 1.0}}

          _ ->
            {:error, {:validation, %{lat: ["lat and lng are required for scope=nearby"]}}}
        end

      _ ->
        {:error, {:validation, %{scope: ["must be one of city, state, country, nearby"]}}}
    end
  end

  # One statement per scope (only fixed SQL fragments are chosen, never user text), so the
  # planner sees one simple filter and estimates the scoped set correctly: city/state use the
  # lower() expression indexes, nearby the GiST on places. The counts are joined from the
  # scoped users through the foreign-key indexes.
  @scope_filters %{
    "country" => "",
    "city" => "AND lower(u.city) = lower($3::text)",
    "state" => "AND lower(u.state) = lower($3::text)",
    "nearby" => """
    AND u.id IN (SELECT p.user_id FROM places p WHERE p.kind = 'volunteer'
      AND ST_DWithin(p.geo, ST_SetSRID(ST_MakePoint($3::float8, $4::float8), 4326)::geography, $5::float8))
    """
  }

  @leaderboard_sql """
  WITH scoped AS MATERIALIZED (
    SELECT u.id, u.name, u.avatar_key, u.city, u.sos_id, u.show_full_name, u.is_ambassador FROM users u
    WHERE u.status = 'active' __SCOPE__
  ),
  ref AS (
    SELECT s.id AS uid, count(*) AS n FROM scoped s JOIN referrals r ON r.referrer_id = s.id GROUP BY 1
  ),
  ref_places AS (
    SELECT s.id AS uid, count(p.id) AS n FROM scoped s
    JOIN referrals r ON r.referrer_id = s.id
    JOIN places p ON p.user_id = r.referred_id AND p.kind = 'volunteer'
    GROUP BY 1
  ),
  own_places AS (
    SELECT s.id AS uid, count(*) AS n FROM scoped s
    JOIN places p ON p.user_id = s.id AND p.kind = 'volunteer' GROUP BY 1
  ),
  own_days AS (
    SELECT s.id AS uid, count(*) AS n FROM scoped s
    JOIN activity_days a ON a.user_id = s.id AND a.day >= $2 GROUP BY 1
  ),
  ref_days AS (
    SELECT s.id AS uid, count(*) AS n FROM scoped s
    JOIN referrals r ON r.referrer_id = s.id
    JOIN activity_days a ON a.user_id = r.referred_id AND a.day >= $2
    GROUP BY 1
  ),
  scores AS (
    SELECT s.id, s.name, s.avatar_key, s.city, s.sos_id, s.show_full_name, s.is_ambassador,
      coalesce(ref.n, 0) AS referrals, coalesce(rp.n, 0) AS referral_places,
      coalesce(op.n, 0) AS own_places, coalesce(od.n, 0) AS active_days,
      coalesce(rd.n, 0) AS referral_active_days
    FROM scoped s
    LEFT JOIN ref ON ref.uid = s.id
    LEFT JOIN ref_places rp ON rp.uid = s.id
    LEFT JOIN own_places op ON op.uid = s.id
    LEFT JOIN own_days od ON od.uid = s.id
    LEFT JOIN ref_days rd ON rd.uid = s.id
  ),
  ranked AS (
    SELECT *,
      (10 * referrals + 100 * referral_places + 50 * own_places
        + LEAST(200, 10 * active_days) + LEAST(200, 5 * referral_active_days))::int AS score
    FROM scores
  ),
  numbered AS (
    SELECT *, row_number() OVER (ORDER BY score DESC, id ASC) AS rank FROM ranked
  )
  SELECT id, name, avatar_key, city, sos_id, show_full_name, is_ambassador, score, rank, referrals, referral_places, own_places,
    active_days, referral_active_days
  FROM numbered WHERE __ROWS__ ORDER BY rank
  """

  @doc "The leaderboard SQL for a scope and its parameters."
  def leaderboard_query(me_id, {scope, text, lng, lat, radius}, rows \\ :top) do
    since = Date.add(Clock.today_ist(), -30)

    sql =
      @leaderboard_sql
      |> String.replace("__SCOPE__", Map.fetch!(@scope_filters, scope))
      |> String.replace(
        "__ROWS__",
        if(rows == :all, do: "rank > 0 OR id = $1", else: "rank <= 100 OR id = $1")
      )

    params =
      case scope do
        "country" -> [me_id, since]
        s when s in ["city", "state"] -> [me_id, since, text]
        "nearby" -> [me_id, since, lng, lat, radius]
      end

    {sql, params}
  end

  # sobelow_skip ["SQL.Query"]
  defp run_leaderboard(me_id, scope) do
    {sql, params} = leaderboard_query(me_id, scope)
    %{rows: rows} = Repo.query!(sql, params)
    rows = Enum.map(rows, fn r -> @leaderboard_cols |> Enum.zip(r) |> Map.new() end)
    me = Enum.find(rows, &(&1.id == me_id))
    %{top: Enum.filter(rows, &(&1.rank <= 100)), me: me}
  end

  # ------------------------------------------------------------------ certificate

  def certificate(%User{} = user) do
    helped =
      Repo.aggregate(from(r in SosBharat.Safety.Responder, where: r.user_id == ^user.id), :count)

    places =
      Repo.aggregate(
        from(p in SosBharat.Safety.Place, where: p.user_id == ^user.id and p.kind == "volunteer"),
        :count
      )

    %{
      name: user.name,
      since: DateTime.to_date(user.inserted_at),
      sos_helped: helped,
      places: places
    }
  end

  # ------------------------------------------------------------------ suggestions

  @max_suggestions 5

  def list_suggestions(%User{id: id}),
    do: Repo.all(from s in Suggestion, where: s.user_id == ^id, order_by: [desc: s.id])

  def create_suggestion(%User{id: id}, attrs) do
    Repo.transaction(fn ->
      # Serialise per user so the limit holds under concurrent requests.
      Repo.query!("SELECT pg_advisory_xact_lock(hashtext('suggestions'), $1::int)", [id])

      if Repo.aggregate(from(s in Suggestion, where: s.user_id == ^id), :count) >=
           @max_suggestions do
        Repo.rollback(
          {:unprocessable, "suggestion_limit",
           "At most #{@max_suggestions} suggestions per user."}
        )
      end

      case %Suggestion{user_id: id} |> Suggestion.changeset(attrs) |> Repo.insert() do
        {:ok, s} -> s
        {:error, cs} -> Repo.rollback(cs)
      end
    end)
  end
end
