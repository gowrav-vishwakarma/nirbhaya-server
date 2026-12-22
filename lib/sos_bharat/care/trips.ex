defmodule SosBharat.Care.Trips do
  @moduledoc """
  Safe trip, "walk me home" (docs/api.md §9.5). The traveller shares a destination and an
  expected arrival with chosen contacts. The app sends its location while the trip screen is
  open (`PUT /trips/:id/location`); each update reaches the contacts as `trip_update` on their
  `user:<id>` channel.

  `tick/1` (every minute): when the expected arrival + 10 min passes, or no location came for
  10 min, the traveller is asked "Are you OK?"; 2 min later, unanswered, the contacts are alerted.
  `purge/1` (daily) deletes trips 7 days after they end, except trips that became an SOS.
  """
  import Ecto.Query

  alias SosBharat.{Clock, Notifications, RateLimit, Repo}
  alias SosBharat.Accounts.User
  alias SosBharat.Care.{Checkins, Trip}
  alias SosBharat.Safety.{EmergencyContact, Sos}

  @overdue_s 10 * 60
  @silent_s 10 * 60
  @grace_s 2 * 60
  @stale_s 12 * 3600
  @keep_days 7

  # ------------------------------------------------------------------ traveller

  def start(%User{} = user, params, now \\ Clock.now()) do
    dest = params["destination"] || %{}

    with :ok <- RateLimit.check(:trips, "#{user.id}"),
         {:ok, point} <- dest_point(dest),
         :ok <- check_contacts(user, params["share_with"]) do
      end_stale(user.id, now)

      %Trip{user_id: user.id, destination: point}
      |> Trip.create_changeset(
        %{
          "destination_label" => dest["label"],
          "expected_arrival_at" => params["expected_arrival_at"],
          "share_with_contact_ids" => params["share_with"]
        },
        now
      )
      |> Repo.insert()
      |> case do
        {:ok, trip} ->
          trip = locate(trip, params, now)

          notify(
            trip,
            user,
            "#{User.display_name(user)} started a trip",
            "#{User.display_name(user)} is on the way to #{label(trip)}, expected by #{hhmm(trip.expected_arrival_at)}. Tap to follow.",
            "trip_started"
          )

          {:ok, trip}

        err ->
          err
      end
    end
  end

  defp dest_point(dest) do
    case SosBharat.Geo.parse(dest) do
      {:ok, p} -> {:ok, p}
      _ -> {:error, {:validation, %{destination: ["needs valid lat and lng"]}}}
    end
  end

  defp check_contacts(user, ids) when is_list(ids) and ids != [] do
    valid = MapSet.new(Checkins.app_contact_ids(user.id))

    if Enum.all?(ids, &MapSet.member?(valid, &1)),
      do: :ok,
      else:
        {:error,
         {:validation,
          %{share_with: ["must be your accepted emergency contacts who use the app"]}}}
  end

  defp check_contacts(_, _),
    do: {:error, {:validation, %{share_with: ["pick at least one person to share with"]}}}

  # A trip left open long after its expected arrival doesn't block a new one.
  defp end_stale(user_id, now) do
    cutoff = DateTime.add(now, -@stale_s)

    from(t in Trip,
      where: t.user_id == ^user_id and t.status == "active" and t.expected_arrival_at < ^cutoff
    )
    |> Repo.update_all(set: [status: "cancelled", ended_at: now])
  end

  def current(%User{id: uid}),
    do: Repo.one(from t in Trip, where: t.user_id == ^uid and t.status == "active")

  @doc "Open trips shared with me, latest first: the way back to one when its push is gone."
  def shared_with(%User{id: uid}) do
    Repo.all(
      from t in Trip,
        join: c in EmergencyContact,
        on: c.user_id == t.user_id and c.contact_user_id == ^uid and c.status == "accepted",
        join: u in assoc(t, :user),
        where:
          t.status == "active" and u.status == "active" and
            c.id == fragment("ANY(?)", t.share_with_contact_ids),
        order_by: [desc: t.id],
        preload: [user: u]
    )
  end

  @doc "The owner always; a shared contact only while the trip is active."
  def get_for(%User{id: uid}, id) do
    case Repo.get(Trip, id) |> Repo.preload(:user) do
      %Trip{user_id: ^uid} = t ->
        {:ok, t}

      %Trip{status: "active"} = t ->
        if uid in viewer_ids(t), do: {:ok, t}, else: {:error, :not_found}

      _ ->
        {:error, :not_found}
    end
  end

  def get_own(%User{id: uid}, id) do
    case Repo.get(Trip, id) do
      %Trip{user_id: ^uid} = t -> {:ok, t}
      _ -> {:error, :not_found}
    end
  end

  @doc "Location update from the traveller's app. \"Are you OK?\" still needs their tap."
  def update_location(trip, params, now \\ Clock.now())

  def update_location(%Trip{status: "active"} = trip, params, now) do
    case SosBharat.Geo.parse(params) do
      {:ok, _} -> {:ok, locate(trip, params, now)}
      _ -> {:error, {:validation, %{lat: ["lat/lng are invalid"]}}}
    end
  end

  def update_location(_trip, _params, _now), do: ended()

  defp locate(trip, params, now) do
    case SosBharat.Geo.parse(params) do
      {:ok, p} ->
        trip =
          trip
          |> Ecto.Changeset.change(last_location: p, last_location_at: now)
          |> Repo.update!()

        broadcast(trip)
        trip

      _ ->
        trip
    end
  end

  @doc "\"I'm OK\": clears the question and the alert, and may push the expected arrival later (minutes)."
  def ok(trip, params, now \\ Clock.now())

  def ok(%Trip{status: "active"} = trip, params, now) do
    extend = params["extend_min"]

    expected =
      if is_integer(extend) and extend in 1..120,
        do: Enum.max([trip.expected_arrival_at, now], DateTime) |> DateTime.add(extend * 60),
        else: trip.expected_arrival_at

    told = trip.alerted_at != nil

    # Clearing alerted_at too: if they go quiet again, the contacts must hear again.
    trip =
      trip
      |> Ecto.Changeset.change(
        asked_at: nil,
        alerted_at: nil,
        expected_arrival_at: expected,
        last_location_at: now
      )
      |> Repo.update!()

    if told, do: notify_ok(trip)
    broadcast(trip)
    {:ok, trip}
  end

  def ok(_trip, _params, _now), do: ended()

  def arrived(%Trip{status: "active"} = trip) do
    trip = finish(trip, "arrived")
    user = Repo.get!(User, trip.user_id)

    notify(
      trip,
      user,
      "#{User.display_name(user)} arrived",
      "#{User.display_name(user)} reached #{label(trip)} safely.",
      "trip_arrived"
    )

    {:ok, trip}
  end

  def arrived(_), do: ended()

  def cancel(%Trip{status: "active"} = trip) do
    trip = finish(trip, "cancelled")
    user = Repo.get!(User, trip.user_id)

    notify(
      trip,
      user,
      "#{User.display_name(user)} ended the trip",
      "#{User.display_name(user)} stopped sharing the trip to #{label(trip)}.",
      "trip_cancelled"
    )

    {:ok, trip}
  end

  def cancel(_), do: ended()

  @doc "Turns the trip into an SOS (countdown 0) from the last known location."
  def sos(%Trip{status: "active"} = trip, %User{} = user, params) do
    loc =
      case SosBharat.Geo.to_map(trip.last_location) do
        nil -> %{}
        %{lat: lat, lng: lng} -> %{"lat" => lat, "lng" => lng}
      end

    sos_params =
      loc
      |> Map.merge(Map.take(params, ["lat", "lng", "threat"]))
      |> Map.merge(%{
        "countdown_s" => 0,
        "trigger_source" => "other",
        "note" => "Safe trip to #{label(trip)}"
      })

    with {:ok, event, _} <- Sos.create(user, sos_params, "trip-#{trip.id}") do
      trip =
        trip
        |> Ecto.Changeset.change(status: "sos", sos_event_id: event.id, ended_at: Clock.now())
        |> Repo.update!()

      reload(viewer_ids(trip))
      broadcast(trip)
      {:ok, trip, event}
    end
  end

  def sos(_trip, _user, _params), do: ended()

  defp finish(trip, status) do
    trip = trip |> Ecto.Changeset.change(status: status, ended_at: Clock.now()) |> Repo.update!()
    broadcast(trip)
    trip
  end

  defp ended, do: {:error, {:unprocessable, "trip_ended", "This trip has already ended."}}

  # ------------------------------------------------------------------ the minute tick

  def tick(now \\ Clock.now()) do
    overdue = DateTime.add(now, -@overdue_s)
    silent = DateTime.add(now, -@silent_s)
    graced = DateTime.add(now, -@grace_s)

    # 1. Ask the traveller.
    ask =
      Repo.all(
        from t in Trip,
          where:
            t.status == "active" and is_nil(t.asked_at) and is_nil(t.alerted_at) and
              (t.expected_arrival_at <= ^overdue or
                 coalesce(t.last_location_at, t.inserted_at) <= ^silent)
      )

    for t <- ask do
      Repo.update!(Ecto.Changeset.change(t, asked_at: now))

      Notifications.push(
        t.user_id,
        "Are you OK?",
        "You haven't reached #{label(t)} yet. Tap to say you're OK, or your contacts will be told in 2 minutes.",
        %{type: "trip_check", trip_id: t.id, route: "/trips/#{t.id}"},
        channel: "safety"
      )

      # An open app asks at once (push may be off, e.g. on the web).
      reload([t.user_id])
    end

    # 2. No answer within the grace: alert the contacts.
    alert =
      Repo.all(
        from t in Trip,
          where:
            t.status == "active" and is_nil(t.alerted_at) and not is_nil(t.asked_at) and
              t.asked_at <= ^graced,
          preload: :user
      )

    for t <- alert do
      t = Repo.update!(Ecto.Changeset.change(t, alerted_at: now))
      name = User.display_name(t.user)

      viewers = viewer_ids(t)

      Notifications.push(
        viewers,
        "Check on #{name}",
        "#{name} hasn't reached #{label(t)} and didn't answer. Call them, or raise an SOS for them.",
        %{type: "trip_alert", trip_id: t.id, user_id: t.user_id, route: "/trips/#{t.id}"}
        |> Map.merge(location_data(t)),
        channel: "safety"
      )

      reload([t.user_id | viewers])
      broadcast(t)
    end

    :ok
  end

  @doc "Deletes trips (and their locations) 7 days after they end, except SOS ones."
  def purge(now \\ Clock.now()) do
    cutoff = DateTime.add(now, -@keep_days * 86_400)

    {n, _} =
      from(t in Trip,
        where: t.status in ["arrived", "cancelled"] and t.ended_at < ^cutoff
      )
      |> Repo.delete_all()

    {:ok, n}
  end

  # ------------------------------------------------------------------ helpers

  @doc "User ids of the contacts this trip is shared with (accepted, on the app)."
  def viewer_ids(%Trip{user_id: uid, share_with_contact_ids: ids}) do
    Repo.all(
      from c in EmergencyContact,
        where:
          c.user_id == ^uid and c.id in ^ids and c.status == "accepted" and
            not is_nil(c.contact_user_id),
        select: c.contact_user_id
    )
  end

  # A trip started, was answered or ended: a push, and open apps reload.
  defp notify(trip, _user, title, body, type) do
    viewers = viewer_ids(trip)
    reload(viewers)

    Notifications.push(
      viewers,
      title,
      body,
      %{type: type, trip_id: trip.id, user_id: trip.user_id, route: "/trips/#{trip.id}"},
      channel: "safety"
    )
  end

  defp notify_ok(trip) do
    user = Repo.get!(User, trip.user_id)

    notify(
      trip,
      user,
      "#{User.display_name(user)} is OK",
      "#{User.display_name(user)} answered: all OK.",
      "trip_ok"
    )
  end

  defp reload(user_ids),
    do: Enum.each(user_ids, &Notifications.broadcast(&1, "care_update", %{}))

  defp broadcast(trip) do
    payload = %{
      trip_id: trip.id,
      status: trip.status,
      last_location: SosBharat.Geo.to_map(trip.last_location),
      last_location_at: trip.last_location_at,
      expected_arrival_at: trip.expected_arrival_at
    }

    for uid <- viewer_ids(trip), do: Notifications.broadcast(uid, "trip_update", payload)
    :ok
  end

  defp location_data(t) do
    case SosBharat.Geo.to_map(t.last_location) do
      nil -> %{}
      m -> Map.put(m, :location_at, t.last_location_at)
    end
  end

  defp label(%Trip{destination_label: l}) when is_binary(l) and l != "", do: l
  defp label(_), do: "their destination"

  defp hhmm(%DateTime{} = at),
    do: at |> DateTime.add(19_800) |> DateTime.to_time() |> Time.to_string() |> String.slice(0, 5)
end
