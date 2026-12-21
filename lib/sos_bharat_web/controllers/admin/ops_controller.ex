defmodule SosBharatWeb.Admin.OpsController do
  @moduledoc "Admin: stats, SOS monitor, users, posts/reports, config, audit, broadcast."
  use SosBharatWeb, :controller
  alias SosBharat.{Accounts, Admin, AuditLog, Community, Repo}
  alias SosBharat.Moderation.Scope
  alias SosBharat.Safety.Sos

  defp permit(conn, perm), do: Policy.authorize(:admin, admin(conn), perm)

  # A scoped admin gets 404 for anything outside their districts/states (docs/moderation.md).
  defp in_scope(conn, resource, id) do
    if Scope.visible?(admin(conn), resource, id), do: :ok, else: {:error, :not_found}
  end

  defp actor(conn), do: {:admin, admin(conn).id}

  # ---------------------------------------------------------------- stats
  def stats(conn, params) do
    with :ok <- permit(conn, "stats.read"), do: json(conn, Admin.stats(params, admin(conn)))
  end

  def heatmap(conn, params) do
    with :ok <- permit(conn, "stats.read"),
         do: json(conn, Admin.sos_heatmap(params, admin(conn)))
  end

  # ---------------------------------------------------------------- SOS
  def sos_index(conn, params) do
    with :ok <- permit(conn, "sos.read"),
         {:ok, rows, next} <- Admin.list_sos(params, admin(conn)) do
      json(
        conn,
        Views.page(rows, next, &Views.sos_event(&1, %{owner: Views.user_summary(&1.user)}))
      )
    end
  end

  def sos_show(conn, %{"id" => id}) do
    with :ok <- permit(conn, "sos.read"),
         :ok <- in_scope(conn, :sos, int_id(id)),
         {:ok, d} <- Admin.sos_detail(id) do
      conn
      |> audit_phone_view("sos_events.show", d.owner && d.owner.id)
      |> json(
        Views.sos_details(d, :admin)
        |> Map.merge(%{
          timeline: Enum.map(d.timeline, &Views.audit/1),
          trail:
            Enum.map(
              d.trail,
              &%{
                location: SosBharat.Geo.to_map(&1.geo),
                accuracy_m: &1.accuracy_m,
                recorded_at: &1.recorded_at
              }
            ),
          alerts:
            Enum.map(
              d.alerts,
              &Map.put(
                Views.alert(%{&1 | sos_event: %Ecto.Association.NotLoaded{}}),
                :recipient,
                Views.user_summary(&1.recipient)
              )
            ),
          feedback: Enum.map(d.feedback, &Views.feedback/1),
          recording_url: d.recording_url
        })
      )
    end
  end

  def sos_action(conn, %{"id" => id, "op" => action} = params) do
    with :ok <- permit(conn, "sos.manage"),
         true <- action in ~w(resolve cancel escalate) || {:error, :not_found},
         :ok <- in_scope(conn, :sos, int_id(id)),
         e when not is_nil(e) <- Sos.get(id),
         {:ok, result} <- run_sos(action, e) do
      AuditLog.record(
        actor(conn),
        "sos.admin_#{action}",
        {:sos_event, e.id},
        %{reason: params["reason"]},
        ip(conn)
      )

      json(conn, result)
    end
  end

  defp run_sos("resolve", e),
    do: with({:ok, e} <- Sos.resolve(e, :system), do: {:ok, Views.sos_event(e)})

  defp run_sos("cancel", e), do: with({:ok, e} <- Sos.cancel(e), do: {:ok, Views.sos_event(e)})

  defp run_sos("escalate", e) do
    cond do
      e.status != "active" ->
        {:error, {:conflict, "sos_not_active", "Only active events can be escalated."}}

      is_nil(e.geo) ->
        {:error, {:unprocessable, "location_pending", "No location yet."}}

      true ->
        with(
          {:ok, n} <- Sos.alert_volunteers(e, min(3, max(2, e.escalation_level + 1))),
          do: {:ok, %{notified: n}}
        )
    end
  end

  def sos_media_token(conn, %{"id" => id}) do
    with :ok <- permit(conn, "sos.watch"),
         :ok <- in_scope(conn, :sos, int_id(id)),
         e when not is_nil(e) <- Sos.get(id) do
      if SosBharat.Safety.SosEvent.open?(e) do
        a = admin(conn)

        token =
          SosBharat.Media.LiveKit.participant_token(
            e.media_room,
            "admin-#{a.id}",
            a.name,
            :observer
          )

        AuditLog.record(actor(conn), "sos.admin_watch", {:sos_event, e.id}, %{}, ip(conn))
        json(conn, SosBharat.Media.LiveKit.media_payload(e.media_room, token))
      else
        {:error, {:conflict, "sos_closed", "This SOS is no longer active."}}
      end
    end
  end

  # ---------------------------------------------------------------- users
  def users(conn, params) do
    with :ok <- permit(conn, "users.read"),
         {:ok, rows, next} <- Admin.list_users(params, admin(conn)) do
      conn
      |> audit_phone_view("users.index", Enum.map(rows, & &1.id))
      |> json(Views.page(rows, next, &Views.admin_user/1))
    end
  end

  def user(conn, %{"id" => id}) do
    with :ok <- permit(conn, "users.read"),
         :ok <- in_scope(conn, :users, int_id(id)),
         {:ok, d} <- Admin.user_detail(int_id(id)) do
      conn
      |> audit_phone_view("users.show", d.user.id)
      |> json(%{
        user: Views.admin_user(d.user),
        devices: Enum.map(d.devices, &Views.device/1),
        contacts:
          Enum.map(
            d.contacts,
            &(%{&1 | contact_user: nil} |> Views.contact() |> Map.put(:phone, &1.phone))
          ),
        places: Enum.map(d.places, &Views.place/1),
        sos_events: Enum.map(d.sos_events, &Views.sos_event/1),
        posts: Enum.map(d.posts, &Views.admin_post(%{&1 | user: %Ecto.Association.NotLoaded{}})),
        points: %{total: d.points.total, recent: Enum.map(d.points.recent, &Views.point_event/1)},
        referrals: d.referrals
      })
    end
  end

  defp with_user(conn, id, perm, fun) do
    with :ok <- permit(conn, perm),
         :ok <- in_scope(conn, :users, int_id(id)),
         u when not is_nil(u) <- Accounts.get_user(int_id(id)),
         do: fun.(u)
  end

  def update_user(conn, %{"id" => id} = params) do
    with_user(conn, id, "users.write", fn u ->
      with {:ok, u} <- Admin.update_user(admin(conn), u, Map.drop(params, ["id"])),
           do: json(conn, Views.admin_user(u))
    end)
  end

  def block_user(conn, %{"id" => id} = params) do
    with_user(conn, id, "users.block", fn u ->
      with {:ok, u} <- Admin.block_user(admin(conn), u, params["reason"]),
           do: json(conn, Views.admin_user(u))
    end)
  end

  def unblock_user(conn, %{"id" => id} = params) do
    with_user(conn, id, "users.block", fn u ->
      with {:ok, u} <- Admin.unblock_user(admin(conn), u, params["reason"]),
           do: json(conn, Views.admin_user(u))
    end)
  end

  def logout_user(conn, %{"id" => id}) do
    with_user(conn, id, "users.write", fn u ->
      Admin.logout_user_everywhere(admin(conn), u)
      no_content(conn)
    end)
  end

  def delete_user(conn, %{"id" => id} = params) do
    with_user(conn, id, "users.delete", fn u ->
      with {:ok, _} <- Admin.delete_user(admin(conn), u, params["reason"]),
           do: conn |> put_status(202) |> json(%{status: "purging"})
    end)
  end

  # ---------------------------------------------------------------- posts & reports
  def posts(conn, params) do
    with :ok <- permit(conn, "posts.read"),
         {:ok, rows, next} <- Admin.list_posts(params, admin(conn)),
         do: json(conn, Views.page(rows, next, &Views.admin_post/1))
  end

  def moderate_post(conn, %{"id" => id} = params) do
    with :ok <- permit(conn, "posts.moderate"),
         :ok <- in_scope(conn, :posts, int_id(id)),
         p when not is_nil(p) <- Repo.get(Community.Post, int_id(id)),
         {:ok, p} <- Admin.moderate_post(admin(conn), p, params),
         do: json(conn, Views.admin_post(p))
  end

  def reports(conn, params) do
    with :ok <- permit(conn, "posts.read"),
         {:ok, rows, next} <- Admin.list_reports(params, admin(conn)),
         do: json(conn, Views.page(rows, next, &Views.report/1))
  end

  def resolve_report(conn, %{"id" => id} = params) do
    with :ok <- permit(conn, "posts.moderate"),
         :ok <- in_scope(conn, :reports, int_id(id)),
         {:ok, r} <- Admin.resolve_report(admin(conn), int_id(id), params["action"]),
         do: json(conn, Views.report(Repo.preload(r, [post: :user, reporter: []], force: true)))
  end

  # ---------------------------------------------------------------- config
  def config(conn, _) do
    with :ok <- permit(conn, "config.read"), do: json(conn, %{data: Admin.list_config()})
  end

  def put_config(conn, %{"key" => key} = params) do
    with :ok <- permit(conn, "config.write"),
         {:ok, r} <- Admin.put_config(admin(conn), key, params["value"]),
         do: json(conn, r)
  end

  # ---------------------------------------------------------------- audit, feedback, suggestions
  def audit(conn, params) do
    with :ok <- permit(conn, "audit.read"),
         {:ok, rows, next} <- Admin.list_audit(params, admin(conn)),
         do: json(conn, Views.page(rows, next, &Views.audit/1))
  end

  def suggestions(conn, params) do
    with :ok <- permit(conn, "feedback.read"),
         {:ok, rows, next} <- Admin.list_suggestions(params),
         do:
           json(
             conn,
             Views.page(
               rows,
               next,
               &Map.put(Views.suggestion(&1), :user, Views.user_summary(&1.user))
             )
           )
  end

  def feedback(conn, params) do
    with :ok <- permit(conn, "feedback.read"),
         {:ok, rows, next} <- Admin.list_feedback(params, admin(conn)) do
      json(
        conn,
        Views.page(
          rows,
          next,
          &Map.merge(Views.feedback(&1), %{
            giver: Views.user_summary(&1.giver),
            receiver: Views.user_summary(&1.receiver)
          })
        )
      )
    end
  end

  # ---------------------------------------------------------------- broadcast
  def broadcast(conn, params) do
    with :ok <- permit(conn, "notify.send"),
         {:ok, r} <- Admin.broadcast(admin(conn), params),
         do: json(conn, r)
  end
end
