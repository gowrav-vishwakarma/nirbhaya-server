defmodule SosBharatWeb.Admin.CareController do
  @moduledoc "Admin (§9.7): check-in and trip aggregates (`care.read`), audited Investigate (`care.investigate`)."
  use SosBharatWeb, :controller
  alias SosBharat.Care.Stats

  # GET /care/stats?days=14
  def stats(conn, params) do
    days =
      case Integer.parse(to_string(params["days"] || "14")) do
        {n, ""} -> n
        _ -> 14
      end

    with :ok <- Policy.authorize(:admin, admin(conn), "care.read"),
         do: json(conn, Stats.summary(days))
  end

  # POST /care/investigate {user_id, reason}
  def investigate(conn, params) do
    uid = if is_integer(params["user_id"]), do: params["user_id"], else: int_id(params["user_id"])

    with :ok <- Policy.authorize(:admin, admin(conn), "care.investigate"),
         {:ok, r} <- Stats.investigate(admin(conn), uid, params["reason"], ip(conn)) do
      json(conn, %{
        user: Views.admin_user(r.user),
        checkins: Enum.map(r.checkins, &%{date: &1.day, status: &1.status, at: &1.ok_at}),
        trips:
          Enum.map(
            r.trips,
            &%{
              id: &1.id,
              destination_label: &1.destination_label,
              started_at: &1.inserted_at,
              expected_arrival_at: &1.expected_arrival_at,
              status: &1.status,
              alerted_at: &1.alerted_at,
              ended_at: &1.ended_at
            }
          )
      })
    end
  end
end
