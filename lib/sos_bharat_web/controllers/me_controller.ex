defmodule SosBharatWeb.MeController do
  use SosBharatWeb, :controller
  alias SosBharat.{Accounts, Community, Rewards}

  defp render_me(conn, user), do: json(conn, Views.user_private(user, Accounts.counts(user)))

  def show(conn, _), do: render_me(conn, me(conn))

  def update(conn, params) do
    with {:ok, user} <- Accounts.update_profile(me(conn), params), do: render_me(conn, user)
  end

  def settings(conn, params) do
    with {:ok, user} <- Accounts.update_settings(me(conn), params), do: render_me(conn, user)
  end

  def avatar(conn, %{"upload_id" => id}) do
    with {:ok, user} <- Accounts.set_avatar(me(conn), id), do: render_me(conn, user)
  end

  def avatar(_conn, _), do: {:error, {:validation, %{upload_id: ["can't be blank"]}}}

  def device(conn, params) do
    with {:ok, device} <-
           Accounts.upsert_device(
             me(conn),
             Map.take(params, ~w(device_uid platform app_version push_token))
           ) do
      json(conn, Views.device(device))
    end
  end

  def request_deletion(conn, params) do
    with {:ok, user} <- Accounts.request_deletion(me(conn), params["reason"]),
         do: render_me(conn, user)
  end

  def cancel_deletion(conn, _) do
    with {:ok, user} <- Accounts.cancel_deletion(me(conn)), do: render_me(conn, user)
  end

  def activity(conn, _) do
    with {:ok, r} <- Accounts.record_activity(me(conn)), do: json(conn, r)
  end

  def referrals(conn, _), do: json(conn, Accounts.referral_info(me(conn)))

  def usage(conn, _), do: json(conn, Community.usage(me(conn)))

  def rotate_sos_id(conn, _) do
    with {:ok, user} <- Accounts.rotate_sos_id(me(conn)), do: render_me(conn, user)
  end

  def neighbourhood(conn, params) do
    with {:ok, n} <- SosBharat.Neighbourhood.for_user(me(conn), params) do
      sections =
        Map.new(n.sections, fn
          {"shops_new", shops} -> {"shops_new", Enum.map(shops, &Views.shop(&1))}
          {kind, posts} -> {kind, Enum.map(posts, &Views.post/1)}
        end)

      json(conn, %{n | sections: sections})
    end
  end

  def points(conn, _) do
    %{total: total, recent: recent} = Rewards.my_points(me(conn))
    json(conn, %{total: total, recent: Enum.map(recent, &Views.point_event/1)})
  end

  # §8.2: foreground-only last known location, for trusted contacts.
  def last_location(conn, params) do
    with {:ok, stored} <- Accounts.put_last_location(me(conn), params),
         do: json(conn, %{stored: stored})
  end

  def certificate(conn, _), do: json(conn, Rewards.certificate(me(conn)))
end
