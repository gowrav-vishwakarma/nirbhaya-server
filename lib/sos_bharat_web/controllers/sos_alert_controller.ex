defmodule SosBharatWeb.SosAlertController do
  use SosBharatWeb, :controller
  alias SosBharat.Safety.Sos

  def index(conn, params) do
    with {:ok, rows, next} <- Sos.list_alerts(me(conn), params),
         do: json(conn, Views.page(rows, next, &Views.alert/1))
  end

  def unread_count(conn, _), do: json(conn, %{count: Sos.unread_count(me(conn))})

  def show(conn, %{"id" => id}) do
    with {:ok, a} <- fetch(conn, id),
         do: json(conn, a |> SosBharat.Repo.preload(:sos_event) |> Views.alert())
  end

  def seen(conn, %{"id" => id}) do
    with {:ok, a} <- fetch(conn, id), {:ok, a} <- Sos.mark_seen(a), do: json(conn, Views.alert(a))
  end

  def decline(conn, %{"id" => id}) do
    with {:ok, a} <- fetch(conn, id), {:ok, a} <- Sos.decline(a), do: json(conn, Views.alert(a))
  end

  def accept(conn, %{"id" => id}) do
    with {:ok, a} <- fetch(conn, id),
         {:ok, %{alert: a, event: e, media: media}} <- Sos.accept(a, me(conn)) do
      json(conn, %{
        alert: Views.alert(a),
        sos_event: Views.sos_details(Sos.details(e), Sos.viewer_role(e, me(conn))),
        media: media
      })
    end
  end

  def responder(conn, %{"id" => id} = params) do
    with {:ok, a} <- fetch(conn, id),
         {:ok, r} <- Sos.update_responder(a, me(conn), params),
         do: json(conn, Views.responder(r))
  end

  defp fetch(conn, id),
    do: load(Sos.get_alert(id), &Policy.authorize(:respond_alert, me(conn), &1))
end
