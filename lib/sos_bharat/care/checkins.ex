defmodule SosBharat.Care.Checkins do
  @moduledoc """
  Daily check-in (docs/api.md §9.4). Often set up by a son or daughter on an elderly parent's
  phone: "tap I'm OK between 07:00 and 10:00, otherwise alert us".

  Reminders are LOCAL notifications the person's app schedules itself from the schedule (no server
  push, no extra permission). The server only acts when it matters: `tick/1` (Oban cron, every
  5 min) marks the day missed once `deadline` passes without an "I'm OK" and pushes one alert to
  the chosen contacts. A late "I'm OK" tells the same contacts. Contacts otherwise see today's
  status in the app (`/me/trusted-by`). Times are IST. Alerts go by push to contacts who use the
  app: SMS needs a DLT template.
  """
  import Ecto.Query

  alias SosBharat.{Clock, Notifications, RateLimit, Repo}
  alias SosBharat.Accounts.User
  alias SosBharat.Care.{Checkin, CheckinSchedule, CheckinSuggestion}
  alias SosBharat.Safety.EmergencyContact

  @ist_offset_s 19_800

  # ------------------------------------------------------------------ schedule

  def get_schedule(%User{id: uid}), do: Repo.get(CheckinSchedule, uid)

  @doc "Creates or replaces my schedule. Contacts must be my own accepted contacts on the app."
  def put_schedule(%User{} = user, params) do
    current = get_schedule(user) || %CheckinSchedule{user_id: user.id}
    cs = CheckinSchedule.changeset(current, params)

    with :ok <- check_contacts(user, Ecto.Changeset.get_field(cs, :notify_contact_ids), cs),
         {:ok, s} <- Repo.insert_or_update(cs) do
      # Those no longer told, too: their card changes as well.
      live_update(Enum.uniq(notify_user_ids(current) ++ notify_user_ids(s)))
      {:ok, s}
    end
  end

  defp check_contacts(user, ids, cs) do
    enabled? = Ecto.Changeset.get_field(cs, :enabled)
    valid = MapSet.new(app_contact_ids(user.id))

    cond do
      Enum.any?(ids, &(not MapSet.member?(valid, &1))) ->
        {:error,
         {:validation,
          %{notify_contact_ids: ["must be your accepted emergency contacts who use the app"]}}}

      enabled? and ids == [] ->
        {:error, {:validation, %{notify_contact_ids: ["pick at least one person to alert"]}}}

      true ->
        :ok
    end
  end

  @doc "My accepted emergency contacts who use the app (contact ids)."
  def app_contact_ids(user_id) do
    Repo.all(
      from c in EmergencyContact,
        where: c.user_id == ^user_id and c.status == "accepted" and not is_nil(c.contact_user_id),
        select: c.id
    )
  end

  @doc "I'm OK for today. A late OK (after the alert) tells the same contacts."
  def ok(%User{} = user, now \\ Clock.now()) do
    day = Clock.today_ist(now)
    row = Repo.get_by(Checkin, user_id: user.id, day: day)

    {:ok, checkin} =
      (row || %Checkin{user_id: user.id, day: day})
      |> Ecto.Changeset.change(status: "ok", ok_at: now)
      |> Repo.insert_or_update()

    with %CheckinSchedule{} = s <- get_schedule(user) do
      live_update(notify_user_ids(s))

      if row && row.alerted_at do
        Notifications.push(
          notify_user_ids(s),
          "#{User.display_name(user)} checked in",
          "#{User.display_name(user)} checked in at #{hhmm(now)}. All OK.",
          %{type: "checkin_ok", user_id: user.id, route: "/me/trusted-by"},
          channel: "safety"
        )
      end
    end

    {:ok, checkin}
  end

  def history(%User{id: uid}, params) do
    to = parse_date(params["to"]) || Clock.today_ist()
    from = parse_date(params["from"]) || Date.add(to, -30)

    Repo.all(
      from c in Checkin,
        where: c.user_id == ^uid and c.day >= ^from and c.day <= ^to,
        order_by: [desc: c.day]
    )
  end

  defp parse_date(s) when is_binary(s) do
    case Date.from_iso8601(s) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp parse_date(_), do: nil

  @doc """
  Today's check-in status of each person (by user id) for `viewer_id`, but only for people who
  put the viewer on their notify list: `%{user_id => %{status, ok_at, window_start, deadline}}`,
  status `ok|missed|pending|paused`.
  """
  def status_for_viewer(viewer_id, user_ids, now \\ Clock.now()) do
    day = Clock.today_ist(now)

    from(s in CheckinSchedule,
      join: c in EmergencyContact,
      on: c.user_id == s.user_id and c.contact_user_id == ^viewer_id,
      left_join: k in Checkin,
      on: k.user_id == s.user_id and k.day == ^day,
      where:
        s.user_id in ^user_ids and s.enabled and c.id == fragment("ANY(?)", s.notify_contact_ids),
      select:
        {s.user_id,
         %{
           status: k.status,
           ok_at: k.ok_at,
           window_start: s.window_start,
           deadline: s.deadline,
           paused: not is_nil(s.paused_until) and s.paused_until >= ^day
         }}
    )
    |> Repo.all()
    |> Map.new(fn {uid, m} ->
      status = m.status || if(m.paused, do: "paused", else: "pending")
      {uid, m |> Map.delete(:paused) |> Map.put(:status, status)}
    end)
  end

  # ------------------------------------------------------------------ suggestions

  @doc "A trusted contact (can_raise_sos) suggests a schedule to the person (§9.4)."
  def suggest(%User{} = from, to_user_id, params) do
    trusted? =
      Repo.exists?(
        from c in EmergencyContact,
          where:
            c.user_id == ^to_user_id and c.contact_user_id == ^from.id and c.status == "accepted" and
              c.can_raise_sos
      )

    if trusted? do
      with :ok <- RateLimit.check(:checkin_suggestions, "#{from.id}:#{to_user_id}"),
           {:ok, s} <-
             %CheckinSuggestion{from_user_id: from.id, to_user_id: to_user_id}
             |> CheckinSuggestion.changeset(params)
             |> Repo.insert() do
        Notifications.push(
          to_user_id,
          "Daily check-in suggested",
          "#{User.display_name(from)} suggests a daily check-in, #{hhmm(s.window_start)}–#{hhmm(s.deadline)}",
          %{type: "checkin_suggestion", suggestion_id: s.id, route: "/checkin"}
        )

        live_update([to_user_id])
        {:ok, Repo.preload(s, :from_user)}
      end
    else
      {:error, :not_found}
    end
  end

  def pending_suggestions(%User{id: uid}) do
    Repo.all(
      from s in CheckinSuggestion,
        where: s.to_user_id == ^uid and s.status == "pending",
        order_by: [desc: s.inserted_at],
        preload: [:from_user]
    )
  end

  @doc "Accepting applies the suggested window and adds the suggester to the notify list."
  def decide_suggestion(%User{id: uid} = me, id, decision)
      when decision in ["accepted", "declined"] do
    case Repo.get(CheckinSuggestion, id) do
      %CheckinSuggestion{to_user_id: ^uid, status: "pending"} = s ->
        Repo.transaction(fn ->
          s =
            s
            |> Ecto.Changeset.change(status: decision, decided_at: Clock.now())
            |> Repo.update!()

          if decision == "accepted", do: apply_suggestion(me, s)
          Repo.preload(s, :from_user)
        end)
        |> tap(fn _ -> live_update([s.from_user_id]) end)

      %CheckinSuggestion{to_user_id: ^uid} ->
        {:error, {:unprocessable, "already_decided", "This suggestion was already answered."}}

      _ ->
        {:error, :not_found}
    end
  end

  defp apply_suggestion(me, s) do
    contact_id =
      Repo.one(
        from c in EmergencyContact,
          where:
            c.user_id == ^me.id and c.contact_user_id == ^s.from_user_id and
              c.status == "accepted",
          select: c.id,
          limit: 1
      )

    current = get_schedule(me)
    existing = if current, do: current.notify_contact_ids, else: []
    ids = Enum.uniq(existing ++ List.wrap(contact_id))

    (current || %CheckinSchedule{user_id: me.id})
    |> CheckinSchedule.changeset(%{
      enabled: true,
      window_start: s.window_start,
      deadline: s.deadline,
      days: s.days,
      notify_contact_ids: ids,
      paused_until: nil
    })
    |> Repo.insert_or_update!()
  end

  # ------------------------------------------------------------------ the 5-minute tick

  @doc "Alerts due at `now`. Idempotent: the alert is stamped on today's row."
  def tick(now \\ Clock.now()) do
    local = DateTime.add(now, @ist_offset_s)
    day = DateTime.to_date(local)
    time = DateTime.to_time(local)
    weekday = Date.day_of_week(day)

    schedules =
      Repo.all(
        from s in CheckinSchedule,
          join: u in User,
          on: u.id == s.user_id,
          where:
            s.enabled and s.deadline <= ^time and u.status == "active" and
              (is_nil(s.paused_until) or s.paused_until < ^day) and
              fragment("? = ANY(?)", ^weekday, s.days),
          select: {s, u}
      )

    rows =
      from(c in Checkin,
        where: c.day == ^day and c.user_id in ^Enum.map(schedules, &elem(&1, 0).user_id)
      )
      |> Repo.all()
      |> Map.new(&{&1.user_id, &1})

    for {s, u} <- schedules,
        # A schedule set up after today's window opened starts tomorrow.
        DateTime.compare(s.updated_at, window_start_utc(day, s.window_start)) == :lt,
        # (a bare `row = ...` would act as a filter and skip people with no row yet)
        row <- [Map.get(rows, u.id, %Checkin{user_id: u.id, day: day})],
        row.status != "ok" do
      step(s, u, row, time, now)
    end

    :ok
  end

  defp step(s, u, row, time, now) do
    if Time.compare(time, s.deadline) != :lt and is_nil(row.alerted_at) do
      alert(s, u, now)
      save(row, status: "missed", alerted_at: now)
      live_update(notify_user_ids(s))
    end
  end

  defp save(%Checkin{} = row, changes),
    do: row |> Ecto.Changeset.change(changes) |> Repo.insert_or_update!()

  defp alert(s, u, now) do
    data =
      %{type: "checkin_missed", user_id: u.id, route: "/me/trusted-by"}
      |> Map.merge(last_location(s, u, now))

    Notifications.push(
      notify_user_ids(s),
      "#{User.display_name(u)} hasn't checked in",
      "#{User.display_name(u)} didn't tap I'm OK by #{hhmm(s.deadline)} today. Call to check, or raise an SOS for them.",
      data,
      channel: "safety"
    )
  end

  # Shared only when the person chose to, and only if under 24 h old (as §8.2).
  defp last_location(
         %{share_last_location: true},
         %User{last_location: %Geo.Point{coordinates: {lng, lat}}} = u,
         now
       ) do
    if u.last_location_at && DateTime.diff(now, u.last_location_at) < 86_400,
      do: %{lat: lat, lng: lng, location_at: u.last_location_at},
      else: %{}
  end

  defp last_location(_s, _u, _now), do: %{}

  # Open apps reload their check-in and family status (push may be off, e.g. on the web).
  defp live_update(user_ids),
    do: Enum.each(user_ids, &Notifications.broadcast(&1, "care_update", %{}))

  defp notify_user_ids(%CheckinSchedule{user_id: uid, notify_contact_ids: ids}) do
    Repo.all(
      from c in EmergencyContact,
        where:
          c.user_id == ^uid and c.id in ^ids and c.status == "accepted" and
            not is_nil(c.contact_user_id),
        select: c.contact_user_id
    )
  end

  defp window_start_utc(day, %Time{} = t) do
    day |> Clock.ist_day_start_utc() |> DateTime.add(Time.diff(t, ~T[00:00:00]))
  end

  defp hhmm(%Time{} = t),
    do: t |> Time.truncate(:second) |> Time.to_string() |> String.slice(0, 5)

  defp hhmm(%DateTime{} = at),
    do: at |> DateTime.add(@ist_offset_s) |> DateTime.to_time() |> hhmm()
end
