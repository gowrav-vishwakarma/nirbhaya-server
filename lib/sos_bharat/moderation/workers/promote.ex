defmodule SosBharat.Moderation.Workers.Promote do
  @moduledoc """
  Daily promotion (docs/moderation.md §4). Thresholds come from `moderation.thresholds`.

  * **district_1** is granted automatically (when `moderation.auto_promote` is on) to adults with
    enough points, an account old enough, a verified phone, a profile district, not muted
    recently, not blocked from promotion and never a moderator before (a revoked or suspended
    grant is not re-granted by the job).
  * **district_2** and **state** only create a pending nomination for an admin, when the current
    rank was held long enough and the reversal rate is below `moderation.max_reversal_rate`.
    A declined nomination isn't repeated for 90 days.
  """
  use Oban.Worker, queue: :default, max_attempts: 3

  import Ecto.Query

  alias SosBharat.Accounts.User
  alias SosBharat.{AuditLog, Clock, Notifications, Repo, Settings}
  alias SosBharat.Geo.Districts
  alias SosBharat.Moderation
  alias SosBharat.Moderation.{Grant, Nomination}

  @batch 500
  @minors ~w(under_13 girl_13_18 boy_13_18)

  @impl Oban.Worker
  def perform(_job) do
    if Moderation.enabled?() do
      granted = if Moderation.auto_promote?(), do: grant_district_1(), else: 0
      nominated = nominate("district_2", "district_1") + nominate("state", "district_2")
      {:ok, %{granted: granted, nominated: nominated}}
    else
      {:ok, :disabled}
    end
  end

  def grant_district_1 do
    t = Moderation.thresholds()["district_1"]
    now = Clock.now()
    joined_before = DateTime.add(now, -t["account_days"] * 86_400, :second)
    quiet_since = DateTime.add(now, -t["quiet_days"] * 86_400, :second)
    tpl = Moderation.template("district_1")

    users =
      Repo.all(
        from u in User,
          left_join: g in Grant,
          on: g.user_id == u.id,
          where: is_nil(g.id),
          where: u.status == "active" and not u.mod_promotion_blocked,
          where: u.points >= ^t["points"] and u.inserted_at <= ^joined_before,
          where: not is_nil(u.verified_at) and not is_nil(u.district_code),
          where: u.age_group not in @minors,
          where: is_nil(u.muted_until) or u.muted_until < ^quiet_since,
          order_by: [desc: u.points],
          limit: @batch
      )

    Enum.count(users, fn u ->
      case Districts.by_code(u.district_code) do
        %{name: name, state: state} ->
          {:ok, g} =
            Repo.insert(%Grant{
              user_id: u.id,
              level: "district",
              rank: "district_1",
              rank_since: now,
              state: state,
              district_code: u.district_code,
              label: "#{name}, #{state}",
              rights: tpl["rights"],
              source: "points"
            })

          AuditLog.record(:system, "moderator.auto_granted", {:grant, g.id}, %{
            user_id: u.id,
            points: u.points
          })

          Notifications.push(
            u.id,
            "You're now a community moderator",
            "Thanks for helping #{name}. Open Moderate in the app to review reports.",
            %{"type" => "moderation", "route" => "/moderate"}
          )

          Moderation.tell(u.id)
          true

        nil ->
          false
      end
    end)
  end

  def nominate(rank, from_rank) do
    t = Moderation.thresholds()[rank]
    now = Clock.now()
    held_since = DateTime.add(now, -t["held_days"] * 86_400, :second)
    declined_since = DateTime.add(now, -90 * 86_400, :second)
    max_rate = max_reversal_rate()

    candidates =
      Repo.all(
        from g in Grant,
          join: u in assoc(g, :user),
          as: :u,
          where: g.rank == ^from_rank and g.status == "active",
          where: g.rank_since <= ^held_since,
          where:
            u.status == "active" and not u.mod_promotion_blocked and u.points >= ^t["points"],
          where:
            not exists(
              from n in Nomination,
                where:
                  n.user_id == parent_as(:u).id and
                    (n.status == "pending" or
                       (n.status == "declined" and n.rank == ^rank and
                          n.decided_at >= ^declined_since))
            ),
          select: {g, u},
          limit: @batch
      )

    Enum.count(candidates, fn {g, u} ->
      rate = Moderation.reversal_rate(u.id)

      if is_nil(rate) or rate <= max_rate do
        %Nomination{
          user_id: u.id,
          rank: rank,
          state: g.state || u.state,
          district_code: g.district_code,
          points: u.points
        }
        |> Repo.insert(on_conflict: :nothing)
        |> case do
          {:ok, %Nomination{id: id}} when not is_nil(id) -> true
          _ -> false
        end
      else
        false
      end
    end)
  end

  defp max_reversal_rate do
    case Settings.get("moderation.max_reversal_rate") do
      r when is_number(r) and r >= 0 and r <= 1 -> r
      _ -> 0.3
    end
  end
end
