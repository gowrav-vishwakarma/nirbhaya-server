defmodule SosBharatWeb.CheckinController do
  @moduledoc "Daily check-in (§9.4)."
  use SosBharatWeb, :controller
  alias SosBharat.Care.Checkins

  # GET /me/checkin
  def show(conn, _) do
    json(conn, %{
      schedule: schedule(Checkins.get_schedule(me(conn))),
      today: today(me(conn)),
      suggestions: Enum.map(Checkins.pending_suggestions(me(conn)), &suggestion/1)
    })
  end

  # PUT /me/checkin {enabled, window_start, deadline, days, notify_contact_ids, share_last_location, paused_until}
  def update(conn, params) do
    with {:ok, s} <- Checkins.put_schedule(me(conn), params),
         do: json(conn, %{schedule: schedule(s), today: today(me(conn))})
  end

  # POST /me/checkin/ok
  def ok(conn, _) do
    with {:ok, c} <- Checkins.ok(me(conn)), do: json(conn, checkin(c))
  end

  # GET /me/checkins?from&to
  def history(conn, params),
    do: json(conn, %{data: Enum.map(Checkins.history(me(conn), params), &checkin/1)})

  # POST /contacts/:user_id/checkin-suggestion {window_start, deadline, days}
  def suggest(conn, %{"user_id" => uid} = params) do
    with {:ok, s} <- Checkins.suggest(me(conn), int_id(uid), params),
         do: created(conn, suggestion(s))
  end

  # POST /checkin-suggestions/:id/accept | /decline
  def accept_suggestion(conn, %{"id" => id}), do: decide(conn, id, "accepted")
  def decline_suggestion(conn, %{"id" => id}), do: decide(conn, id, "declined")

  defp decide(conn, id, decision) do
    with {:ok, s} <- Checkins.decide_suggestion(me(conn), int_id(id), decision) do
      json(conn, %{suggestion: suggestion(s), schedule: schedule(Checkins.get_schedule(me(conn)))})
    end
  end

  defp today(user) do
    case Checkins.history(user, %{"from" => Date.to_iso8601(SosBharat.Clock.today_ist())}) do
      [c | _] -> checkin(c)
      [] -> nil
    end
  end

  defp schedule(nil), do: nil

  defp schedule(s) do
    %{
      enabled: s.enabled,
      window_start: hhmm(s.window_start),
      deadline: hhmm(s.deadline),
      days: s.days,
      notify_contact_ids: s.notify_contact_ids,
      share_last_location: s.share_last_location,
      paused_until: s.paused_until
    }
  end

  defp checkin(c), do: %{day: c.day, status: c.status, ok_at: c.ok_at, alerted_at: c.alerted_at}

  defp suggestion(s) do
    %{
      id: s.id,
      from: Views.user_card(s.from_user),
      window_start: hhmm(s.window_start),
      deadline: hhmm(s.deadline),
      days: s.days,
      status: s.status,
      inserted_at: s.inserted_at
    }
  end

  defp hhmm(%Time{} = t), do: t |> Time.to_string() |> String.slice(0, 5)
end
