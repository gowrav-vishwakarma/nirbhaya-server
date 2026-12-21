defmodule SosBharatWeb.SosEventController do
  use SosBharatWeb, :controller
  alias SosBharat.{RateLimit, Repo}
  alias SosBharat.Safety.Sos

  # Raise SOS for someone (§8.3): same event, `raised_by_id` = me, no media for the raiser.
  def create(conn, %{"for_user_id" => _} = params) do
    with {:ok, key} <- idempotency_key(conn),
         {:ok, event, mode} <- Sos.create_for(me(conn), params, key) do
      body = %{
        sos_event: Views.sos_event(Repo.preload(event, :raised_by)),
        existing: mode == :existing
      }

      conn
      |> put_resp_header("idempotent-replayed", to_string(mode == :replayed))
      |> put_status(if(mode == :created, do: 201, else: 200))
      |> json(body)
    end
  end

  def create(conn, params) do
    user = me(conn)

    with {:ok, key} <- idempotency_key(conn),
         {:ok, event, mode} <- create_once(user, params, key) do
      conn
      |> put_resp_header("idempotent-replayed", to_string(mode == :replayed))
      |> created(%{sos_event: Views.sos_event(event), media: Sos.media_for_owner(event, user)})
    end
  end

  # A replay never counts against the SOS rate limit.
  defp create_once(user, params, key) do
    case Repo.get_by(SosBharat.Safety.SosEvent, user_id: user.id, idempotency_key: key) do
      nil -> with :ok <- RateLimit.check(:sos_create, user.id), do: Sos.create(user, params, key)
      event -> {:ok, event, :replayed}
    end
  end

  defp idempotency_key(conn) do
    case get_req_header(conn, "idempotency-key") do
      [key] when byte_size(key) in 8..128 ->
        {:ok, key}

      _ ->
        {:error, {:validation, %{"idempotency-key": ["header is required (8-128 characters)"]}}}
    end
  end

  def current(conn, _) do
    case Sos.current(me(conn)) do
      nil -> {:error, :not_found}
      e -> json(conn, Views.sos_details(Sos.details(e), :owner))
    end
  end

  def show(conn, %{"id" => id}) do
    with {:ok, e} <- fetch(conn, id, :view_sos),
         do: json(conn, Views.sos_details(Sos.details(e), Sos.viewer_role(e, me(conn))))
  end

  # Owner: threat/note as before. The raiser of a remote SOS: `note` only. A `note` from either
  # is also appended to `notes` with author and time (§8.4).
  def update(conn, %{"id" => id} = params) do
    user = me(conn)

    with {:ok, e} <- fetch(conn, id, :coordinate_sos),
         {:ok, e} <- if(e.user_id == user.id, do: Sos.update(e, params), else: {:ok, e}),
         {:ok, e} <- maybe_note(e, user, params) do
      json(conn, Views.sos_event(Repo.preload(e, :raised_by)))
    end
  end

  defp maybe_note(e, user, %{"note" => note}), do: Sos.add_note(e, user, note)

  defp maybe_note(e, user, _params) do
    if e.user_id == user.id,
      do: {:ok, e},
      else: {:error, {:validation, %{note: ["can't be blank"]}}}
  end

  def owner_ok(conn, %{"id" => id}) do
    with {:ok, e} <- fetch(conn, id, :manage_sos),
         {:ok, e} <- Sos.owner_ok(e),
         do: json(conn, Views.sos_event(e))
  end

  def need_help(conn, %{"id" => id}) do
    with {:ok, e} <- fetch(conn, id, :manage_sos),
         {:ok, e, media} <- Sos.owner_needs_help(e, me(conn)),
         do: json(conn, %{sos_event: Views.sos_event(e), media: media})
  end

  def locations(conn, %{"id" => id} = params) do
    with {:ok, e} <- fetch(conn, id, :manage_sos),
         {:ok, result} <- Sos.record_location(e, params),
         do: conn |> put_status(202) |> json(%{result: result})
  end

  def escalate(conn, %{"id" => id}) do
    with {:ok, e} <- fetch(conn, id, :escalate_sos),
         {:ok, r} <- Sos.escalate_now(e, me(conn)),
         do:
           json(conn, %{notified: r.notified, level: r.level, sos_event: Views.sos_event(r.event)})
  end

  def cancel(conn, %{"id" => id}) do
    with {:ok, e} <- fetch(conn, id, :coordinate_sos),
         {:ok, e} <- Sos.cancel(e, me(conn).id),
         do: json(conn, Views.sos_event(e))
  end

  def resolve(conn, %{"id" => id} = params) do
    user = me(conn)

    with {:ok, e} <- fetch(conn, id, :coordinate_sos),
         actor = if(e.user_id == user.id, do: :owner, else: {:user, user.id}),
         {:ok, e} <- Sos.resolve(e, actor, params),
         do: json(conn, Views.sos_event(e))
  end

  def media_token(conn, %{"id" => id}) do
    with {:ok, e} <- fetch(conn, id, :view_sos),
         {:ok, media} <- Sos.media_token(e, me(conn)),
         do: json(conn, media)
  end

  def feedback_targets(conn, %{"id" => id}) do
    with {:ok, e} <- fetch(conn, id, :coordinate_sos),
         {:ok, rows} <- Sos.feedback_targets(e) do
      json(conn, %{
        data:
          Enum.map(rows, fn r ->
            # Rating screen: first name and SOS ID, never a phone (§6.3).
            %{
              user_id: r.user_id,
              name: SosBharat.Accounts.User.first_name(r),
              user: Views.user_card(r),
              avatar_url: SosBharat.Media.Storage.url(r.avatar_key),
              status: r.status,
              rating: r.rating,
              text: r.text
            }
          end)
      })
    end
  end

  def feedback(conn, %{"id" => id} = params) do
    with {:ok, e} <- fetch(conn, id, :coordinate_sos),
         {:ok, rows} <- Sos.give_feedback(e, me(conn), params["items"]),
         do: json(conn, %{data: Enum.map(rows, &Views.feedback/1)})
  end

  def history(conn, params) do
    with {:ok, rows, next} <- Sos.history(me(conn), params),
         do: json(conn, Views.page(rows, next, &Views.sos_event/1))
  end

  defp fetch(conn, id, action), do: load(Sos.get(id), &Policy.authorize(action, me(conn), &1))
end
