defmodule SosBharat.Care.Stats do
  @moduledoc """
  Admin view of check-ins and safe trips (§9.7): aggregates only. One person's history is behind
  `investigate/3`, which needs a written reason and is audit-logged.
  Trips are deleted 7 days after they end (§9.5), so trip figures cover at most the last 7 days.
  """
  import Ecto.Query

  alias SosBharat.{AuditLog, Clock, Repo}
  alias SosBharat.Accounts.User
  alias SosBharat.Care.{Checkin, CheckinSchedule, Trip}

  @ist "Asia/Kolkata"

  def summary(days \\ 14) do
    days = days |> max(7) |> min(90)
    today = Clock.today_ist()
    from_day = Date.add(today, -(days - 1))
    week_day = Date.add(today, -6)
    since_7d = DateTime.add(Clock.now(), -7 * 86_400)

    ck =
      from(c in Checkin,
        where: c.day >= ^from_day,
        group_by: c.day,
        select:
          {c.day,
           %{
             ok: filter(count(c.id), c.status == "ok"),
             missed: filter(count(c.id), c.status == "missed"),
             alerted: filter(count(c.id), not is_nil(c.alerted_at))
           }}
      )
      |> Repo.all()
      |> Map.new()

    tr =
      from(t in Trip,
        where: t.inserted_at >= ^since_7d,
        group_by: fragment("(? AT TIME ZONE ?)::date", t.inserted_at, @ist),
        select:
          {fragment("(? AT TIME ZONE ?)::date", t.inserted_at, @ist),
           %{
             started: count(t.id),
             arrived: filter(count(t.id), t.status == "arrived"),
             overdue: filter(count(t.id), not is_nil(t.alerted_at)),
             sos: filter(count(t.id), t.status == "sos")
           }}
      )
      |> Repo.all()
      |> Map.new()

    range = Date.range(from_day, today)
    zero_c = %{ok: 0, missed: 0, alerted: 0}
    zero_t = %{started: 0, arrived: 0, overdue: 0, sos: 0}
    week = fn m, zero -> Enum.map(Date.range(week_day, today), &Map.get(m, &1, zero)) end
    sum = fn rows, k -> rows |> Enum.map(& &1[k]) |> Enum.sum() end

    ck7 = week.(ck, zero_c)
    tr7 = week.(tr, zero_t)
    ok7 = sum.(ck7, :ok)
    missed7 = sum.(ck7, :missed)

    %{
      checkins: %{
        enabled_users: Repo.one(from s in CheckinSchedule, where: s.enabled, select: count()),
        ok_rate_7d: if(ok7 + missed7 > 0, do: ok7 / (ok7 + missed7), else: nil),
        missed_7d: missed7,
        alerts_7d: sum.(ck7, :alerted),
        daily:
          Enum.map(range, fn d ->
            r = Map.get(ck, d, zero_c)
            %{date: d, ok: r.ok, missed: r.missed}
          end)
      },
      trips: %{
        started_7d: sum.(tr7, :started),
        arrived_7d: sum.(tr7, :arrived),
        overdue_alerts_7d: sum.(tr7, :overdue),
        converted_to_sos_7d: sum.(tr7, :sos),
        daily:
          Enum.map(Date.range(week_day, today), fn d ->
            r = Map.get(tr, d, zero_t)
            %{date: d, started: r.started, overdue: r.overdue}
          end)
      }
    }
  end

  @doc "One person's last 30 days of check-ins and their kept trips. Needs a reason; audited."
  def investigate(admin, user_id, reason, ip \\ nil) do
    reason = String.trim(to_string(reason || ""))
    user = Repo.get(User, user_id)

    cond do
      String.length(reason) < 10 ->
        {:error, {:validation, %{reason: ["explain why, in at least 10 characters"]}}}

      is_nil(user) ->
        {:error, :not_found}

      true ->
        AuditLog.record(
          {:admin, admin.id},
          "care.investigated",
          {:user, user.id},
          %{reason: reason},
          ip
        )

        from_day = Date.add(Clock.today_ist(), -29)

        checkins =
          Repo.all(
            from c in Checkin,
              where: c.user_id == ^user.id and c.day >= ^from_day,
              order_by: [desc: c.day]
          )

        trips = Repo.all(from t in Trip, where: t.user_id == ^user.id, order_by: [desc: t.id])
        {:ok, %{user: user, checkins: checkins, trips: trips}}
    end
  end
end
