defmodule SosBharat.Accounts do
  @moduledoc """
  Users, OTP sign-in, sessions (access + rotating refresh tokens), devices, accessories,
  referrals, activity days and account deletion.
  """
  import Ecto.Query
  require Logger

  alias Ecto.Multi
  alias SosBharat.{AuditLog, Clock, Phone, RateLimit, Repo, Rewards, Settings}

  alias SosBharat.Accounts.{
    Accessory,
    Device,
    OtpChallenge,
    RefreshToken,
    Referral,
    SosId,
    Tokens,
    User
  }

  alias SosBharat.Safety.{EmergencyContact, Place}
  alias SosBharat.Sms.SmsProvider

  @otp_ttl_s 5 * 60
  @otp_max_attempts 5
  @deletion_grace_days 30

  # ------------------------------------------------------------------ users

  def get_user(id), do: Repo.get(User, id)

  def get_user!(id), do: Repo.get!(User, id)

  def get_user_by_phone(phone), do: Repo.get_by(User, phone: phone)

  def active?(%User{status: "blocked"}), do: false
  def active?(%User{}), do: true

  @doc "Counts shown on the private user view."
  def counts(%User{id: id}) do
    contacts = Repo.aggregate(from(c in EmergencyContact, where: c.user_id == ^id), :count)

    places =
      Repo.aggregate(from(p in Place, where: p.user_id == ^id and p.kind == "volunteer"), :count)

    %{contacts: contacts, volunteer_places: places}
  end

  def update_profile(%User{} = user, attrs) do
    {referral_code, attrs} = Map.pop(attrs, "referral_code")

    Multi.new()
    |> Multi.update(:user, User.profile_changeset(user, attrs))
    |> Multi.run(:referral, fn _repo, %{user: updated} ->
      if referral_code in [nil, ""] do
        {:ok, updated}
      else
        apply_referral(updated, referral_code)
      end
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{referral: updated}} ->
        SosBharat.Moderation.on_place_changed(user, updated)
        {:ok, updated}

      {:error, _step, reason, _} ->
        {:error, reason}
    end
  end

  def update_settings(%User{} = user, attrs),
    do: user |> User.settings_changeset(attrs) |> Repo.update()

  def set_avatar(%User{} = user, upload_id) do
    with {:ok, upload} <- SosBharat.Media.consume_upload(user, upload_id, ["avatar"]) do
      user |> Ecto.Changeset.change(avatar_key: upload.key) |> Repo.update()
    end
  end

  # ------------------------------------------------------------------ OTP

  @doc "Sends a 6-digit OTP. Rate-limited per phone and per IP."
  def send_otp(phone, ip) do
    with {:ok, phone} <- normalize_phone(phone),
         :ok <- RateLimit.check(:otp_per_phone, phone),
         :ok <- RateLimit.check(:otp_per_ip, ip) do
      {code, deliver?} = otp_code(phone)
      now = Clock.now()

      Repo.transaction(fn ->
        from(c in OtpChallenge, where: c.phone == ^phone and is_nil(c.consumed_at))
        |> Repo.update_all(set: [consumed_at: now])

        Repo.insert!(%OtpChallenge{
          phone: phone,
          code_hash: hash_otp(phone, code),
          expires_at: DateTime.add(now, @otp_ttl_s),
          ip: ip
        })
      end)

      if deliver? do
        case SmsProvider.impl().send_otp(phone, code) do
          :ok -> :ok
          {:error, reason} -> {:error, {:sms_failed, reason}}
        end
      else
        :ok
      end
    end
  end

  defp normalize_phone(phone) do
    case Phone.normalize(phone) do
      {:ok, p} -> {:ok, p}
      :error -> {:error, {:validation, %{phone: ["is not a valid phone number"]}}}
    end
  end

  defp otp_code(phone) do
    review = Settings.get("review_accounts", []) |> List.wrap()
    fixed = Application.get_env(:sos_bharat, :fixed_otps, %{})

    case Enum.find(review, &(is_map(&1) and &1["phone"] == phone)) do
      %{"code" => code} when is_binary(code) ->
        {code, false}

      _ ->
        case Map.get(fixed, phone) do
          nil -> {random_code(), true}
          code -> {code, false}
        end
    end
  end

  # Uniform 6-digit code from a CSPRNG (rejection sampling avoids modulo bias).
  defp random_code do
    <<n::unsigned-32>> = :crypto.strong_rand_bytes(4)

    if n < 4_294_000_000,
      do: n |> rem(1_000_000) |> Integer.to_string() |> String.pad_leading(6, "0"),
      else: random_code()
  end

  defp hash_otp(phone, code) do
    secret = Application.fetch_env!(:sos_bharat, :auth)[:otp_pepper]
    :crypto.mac(:hmac, :sha256, secret, phone <> ":" <> code)
  end

  @doc """
  Verifies the OTP, creates the user on first sign-in, registers the device and returns a
  session `%{access_token, refresh_token, expires_in, user, is_new_user}`.
  """
  def verify_otp(params, ip) do
    with {:ok, phone} <- normalize_phone(params["phone"]),
         {:ok, device_attrs} <- device_params(params["device"]),
         :ok <- RateLimit.check(:verify_per_phone, phone),
         :ok <- check_code(phone, to_string(params["code"] || "")),
         {:ok, user, new?} <- get_or_create_user(phone),
         :ok <- ensure_not_blocked(user) do
      user = maybe_referral_on_signup(user, params["referral_code"])
      {:ok, device} = upsert_device(user, device_attrs)

      user =
        user
        |> Ecto.Changeset.change(
          verified_at: user.verified_at || Clock.now(),
          last_seen_at: Clock.now()
        )
        |> Repo.update!()

      AuditLog.record({:user, user.id}, "auth.sign_in", {:device, device.id}, %{new: new?}, ip)
      {:ok, Map.put(issue_session(user, device), :is_new_user, new?)}
    end
  end

  defp device_params(%{} = device) do
    cs = Device.changeset(%Device{}, device)

    if cs.valid?,
      do: {:ok, Map.take(cs.changes, [:device_uid, :platform, :app_version, :push_token])},
      else: {:error, cs}
  end

  defp device_params(_), do: {:error, {:validation, %{device: ["can't be blank"]}}}

  defp check_code(phone, code) do
    now = Clock.now()

    challenge =
      from(c in OtpChallenge,
        where: c.phone == ^phone and is_nil(c.consumed_at) and c.expires_at > ^now,
        order_by: [desc: c.id],
        limit: 1
      )
      |> Repo.one()

    cond do
      is_nil(challenge) ->
        {:error,
         {:unprocessable, "otp_expired", "No valid code for this number. Request a new one."}}

      Plug.Crypto.secure_compare(challenge.code_hash, hash_otp(phone, code)) ->
        challenge |> Ecto.Changeset.change(consumed_at: now) |> Repo.update!()
        :ok

      true ->
        attempts = challenge.attempts + 1
        burn = if attempts >= @otp_max_attempts, do: now, else: nil

        challenge
        |> Ecto.Changeset.change(attempts: attempts, consumed_at: burn)
        |> Repo.update!()

        detail =
          if burn,
            do: "Too many wrong attempts. Request a new code.",
            else: "Wrong code. #{@otp_max_attempts - attempts} attempts left."

        {:error, {:unprocessable, "otp_invalid", detail}}
    end
  end

  defp ensure_not_blocked(%User{status: "blocked"}),
    do: {:error, {:forbidden, "account_blocked", "This account is blocked."}}

  defp ensure_not_blocked(_), do: :ok

  defp get_or_create_user(phone) do
    case get_user_by_phone(phone) do
      %User{} = user ->
        {:ok, user, false}

      nil ->
        Repo.transaction(fn ->
          user = Repo.insert!(%User{phone: phone}, on_conflict: :nothing, conflict_target: :phone)

          if user.id do
            user =
              user
              |> Ecto.Changeset.change(sos_id: SosId.generate())
              |> Repo.update!()

            from(c in EmergencyContact, where: c.phone == ^phone and is_nil(c.contact_user_id))
            |> Repo.update_all(set: [contact_user_id: user.id])

            Rewards.award(user.id, "register_user")
            {user, true}
          else
            {get_user_by_phone(phone), false}
          end
        end)
        |> case do
          {:ok, {user, new?}} -> {:ok, user, new?}
          error -> error
        end
    end
  end

  defp maybe_referral_on_signup(user, code) when is_binary(code) and code != "" do
    case apply_referral(user, code) do
      {:ok, user} -> user
      _ -> user
    end
  end

  defp maybe_referral_on_signup(user, _), do: user

  # ------------------------------------------------------------------ sessions

  defp issue_session(%User{} = user, %Device{} = device) do
    from(t in RefreshToken, where: t.device_id == ^device.id and is_nil(t.revoked_at))
    |> Repo.update_all(set: [revoked_at: Clock.now()])

    {refresh, _} = insert_refresh(user.id, device.id, Ecto.UUID.generate())

    %{
      access_token: Tokens.sign_access(user.id, device.id),
      refresh_token: refresh,
      expires_in: Tokens.access_ttl(),
      user: user
    }
  end

  defp insert_refresh(user_id, device_id, family_id) do
    {token, hash} = Tokens.new_refresh()

    row =
      Repo.insert!(%RefreshToken{
        user_id: user_id,
        device_id: device_id,
        token_hash: hash,
        family_id: family_id,
        expires_at: DateTime.add(Clock.now(), Tokens.refresh_ttl())
      })

    {token, row}
  end

  @doc "Rotates a refresh token. Presenting an already-rotated token revokes its whole family."
  def refresh(token) when is_binary(token) do
    now = Clock.now()

    Repo.transaction(fn ->
      row =
        from(t in RefreshToken, where: t.token_hash == ^Tokens.hash(token), lock: "FOR UPDATE")
        |> Repo.one()

      cond do
        is_nil(row) ->
          Repo.rollback(:invalid)

        DateTime.compare(row.expires_at, now) == :gt and
            Tokens.within_rotation_grace?(row, now) ->
          # A parallel or retried refresh (a lost response on a weak network): a new sibling
          # token in the same family instead of treating it as theft.
          user = Repo.get!(User, row.user_id)
          if user.status == "blocked", do: Repo.rollback(:blocked)
          {new_token, _new_row} = insert_refresh(row.user_id, row.device_id, row.family_id)

          %{
            access_token: Tokens.sign_access(user.id, row.device_id),
            refresh_token: new_token,
            expires_in: Tokens.access_ttl(),
            user: user
          }

        not is_nil(row.revoked_at) ->
          from(t in RefreshToken, where: t.family_id == ^row.family_id and is_nil(t.revoked_at))
          |> Repo.update_all(set: [revoked_at: now])

          Logger.warning("refresh token reuse detected, family revoked", user_id: row.user_id)
          {:reused, row.user_id}

        DateTime.compare(row.expires_at, now) != :gt ->
          Repo.rollback(:invalid)

        true ->
          user = Repo.get!(User, row.user_id)
          if user.status == "blocked", do: Repo.rollback(:blocked)
          {new_token, new_row} = insert_refresh(row.user_id, row.device_id, row.family_id)

          row
          |> Ecto.Changeset.change(revoked_at: now, replaced_by_id: new_row.id)
          |> Repo.update!()

          %{
            access_token: Tokens.sign_access(user.id, row.device_id),
            refresh_token: new_token,
            expires_in: Tokens.access_ttl(),
            user: user
          }
      end
    end)
    |> case do
      {:ok, {:reused, user_id}} ->
        AuditLog.record({:user, user_id}, "auth.refresh_reuse")
        {:error, :unauthorized}

      {:ok, session} ->
        {:ok, session}

      {:error, :blocked} ->
        {:error, {:forbidden, "account_blocked", "This account is blocked."}}

      {:error, _} ->
        {:error, :unauthorized}
    end
  end

  def refresh(_), do: {:error, :unauthorized}

  def logout(user_id, device_id) do
    now = Clock.now()

    from(t in RefreshToken,
      where: t.user_id == ^user_id and t.device_id == ^device_id and is_nil(t.revoked_at)
    )
    |> Repo.update_all(set: [revoked_at: now])

    from(d in Device, where: d.id == ^device_id and d.user_id == ^user_id)
    |> Repo.update_all(set: [push_token: nil, push_token_updated_at: now])

    :ok
  end

  def logout_others(user_id, device_id) do
    from(t in RefreshToken,
      where: t.user_id == ^user_id and t.device_id != ^device_id and is_nil(t.revoked_at)
    )
    |> Repo.update_all(set: [revoked_at: Clock.now()])

    from(d in Device, where: d.user_id == ^user_id and d.id != ^device_id)
    |> Repo.update_all(set: [push_token: nil])

    :ok
  end

  # ------------------------------------------------------------------ devices

  @doc """
  Creates or updates the device row for `(user, device_uid)`. A push token or device id
  belongs to one account only: other users lose it (one account per device for push).
  """
  def upsert_device(%User{id: user_id}, attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    now = Clock.now()

    existing =
      Repo.get_by(Device, user_id: user_id, device_uid: attrs["device_uid"]) ||
        %Device{user_id: user_id}

    cs = Device.changeset(existing, attrs)

    cs =
      if Ecto.Changeset.get_change(cs, :push_token),
        do: Ecto.Changeset.put_change(cs, :push_token_updated_at, now),
        else: cs

    cs = Ecto.Changeset.put_change(cs, :last_seen_at, now)

    with {:ok, device} <- Repo.insert_or_update(cs) do
      if token = device.push_token do
        from(d in Device, where: d.push_token == ^token and d.id != ^device.id)
        |> Repo.update_all(set: [push_token: nil])
      end

      from(d in Device,
        where: d.device_uid == ^device.device_uid and d.user_id != ^user_id
      )
      |> Repo.update_all(set: [push_token: nil])

      {:ok, device}
    end
  end

  def get_device(user_id, device_id), do: Repo.get_by(Device, id: device_id, user_id: user_id)

  # ------------------------------------------------------------------ accessories

  def list_accessories(%User{id: id}),
    do: Repo.all(from a in Accessory, where: a.user_id == ^id, order_by: a.id)

  def create_accessory(%User{id: id}, attrs) do
    if Repo.aggregate(from(a in Accessory, where: a.user_id == ^id), :count) >= 10 do
      {:error, {:unprocessable, "accessory_limit", "At most 10 accessories can be paired."}}
    else
      %Accessory{user_id: id} |> Accessory.changeset(attrs) |> Repo.insert()
    end
  end

  def get_accessory(%User{id: uid}, id), do: fetch(Accessory, id, uid)

  def update_accessory(%Accessory{} = a, attrs),
    do: a |> Accessory.changeset(attrs) |> Repo.update()

  def delete_accessory(%Accessory{} = a), do: Repo.delete(a)

  defp fetch(schema, id, user_id) do
    case Repo.get(schema, id) do
      nil -> {:error, :not_found}
      %{user_id: ^user_id} = row -> {:ok, row}
      _ -> {:error, :not_found}
    end
  end

  # ------------------------------------------------------------------ referrals

  @doc "Links `user` to the owner of `code`. Allowed once per user, ever."
  def apply_referral(%User{} = user, code) when is_binary(code) do
    if user.referred_by_id || Repo.exists?(from r in Referral, where: r.referred_id == ^user.id) do
      {:error, {:unprocessable, "referral_already_set", "A referral code was already applied."}}
    else
      case SosId.lookup(code) do
        %User{id: rid} when rid != user.id ->
          Repo.transaction(fn ->
            referral = Repo.insert!(%Referral{referrer_id: rid, referred_id: user.id})
            user = user |> Ecto.Changeset.change(referred_by_id: rid) |> Repo.update!()
            Rewards.award(rid, "referral_giver", {"referral", referral.id})
            Rewards.award(user.id, "referral_acceptor", {"referral", referral.id})
            user
          end)

        _ ->
          {:error, {:validation, %{referral_code: ["is not a valid referral code"]}}}
      end
    end
  end

  def referral_info(%User{} = user) do
    referred_ids = from(r in Referral, where: r.referrer_id == ^user.id, select: r.referred_id)
    people = Repo.aggregate(from(r in Referral, where: r.referrer_id == ^user.id), :count)

    places =
      from(p in Place,
        where:
          p.kind == "volunteer" and (p.user_id in subquery(referred_ids) or p.user_id == ^user.id)
      )
      |> Repo.aggregate(:count)

    %{
      code: SosId.format(user.sos_id),
      link: "#{Settings.public(:share_base_url)}/login/#{user.sos_id}",
      people_encouraged: people,
      places_secured: places
    }
  end

  # ------------------------------------------------------------------ SOS ID

  @rotate_every_s 30 * 86_400

  @doc "A new SOS ID (§6.1), at most once per 30 days. Referral links stay (they use ids)."
  def rotate_sos_id(%User{} = user) do
    now = Clock.now()

    if user.sos_id_rotated_at && DateTime.diff(now, user.sos_id_rotated_at) < @rotate_every_s do
      {:error, {:limit, "sos_id_rotate_limit", "You can change your SOS ID once every 30 days."}}
    else
      with {:ok, user} <-
             user
             |> Ecto.Changeset.change(sos_id: SosId.generate(), sos_id_rotated_at: now)
             |> Repo.update() do
        AuditLog.record({:user, user.id}, "sos_id.rotated", {:user, user.id})
        {:ok, user}
      end
    end
  end

  @doc "Looks up an active user by SOS ID for `viewer`: 20 lookups a day, then 429."
  def lookup_sos_id(%User{} = viewer, code) do
    with :ok <- RateLimit.check(:sos_id_lookup, viewer.id) do
      case SosId.lookup(code) do
        %User{} = u -> {:ok, u}
        nil -> {:error, {:not_found, "sos_id_not_found", "No one has this SOS ID."}}
      end
    end
  end

  # ------------------------------------------------------------------ activity

  @doc "Records today's app-open (IST day). Points are awarded once per day."
  def record_activity(%User{id: id} = user) do
    day = Clock.today_ist()

    {count, _} =
      Repo.insert_all("activity_days", [%{user_id: id, day: day}], on_conflict: :nothing)

    if count == 1, do: Rewards.award(id, "app_open")

    user |> Ecto.Changeset.change(last_seen_at: Clock.now()) |> Repo.update()
    {:ok, %{day: day, counted: count == 1}}
  end

  # ------------------------------------------------------------------ deletion

  def request_deletion(%User{} = user, reason) do
    now = Clock.now()

    user
    |> Ecto.Changeset.change(
      status: "delete_requested",
      deletion_reason: reason && String.slice(to_string(reason), 0, 1000),
      deletion_requested_at: now,
      delete_after: DateTime.add(now, @deletion_grace_days * 86_400),
      last_location: nil,
      last_location_at: nil,
      last_location_accuracy_m: nil
    )
    |> Repo.update()
    |> tap(fn _ -> AuditLog.record({:user, user.id}, "account.deletion_requested") end)
  end

  def cancel_deletion(%User{status: "delete_requested"} = user) do
    user
    |> Ecto.Changeset.change(
      status: "active",
      deletion_reason: nil,
      deletion_requested_at: nil,
      delete_after: nil
    )
    |> Repo.update()
  end

  def cancel_deletion(%User{}),
    do: {:error, {:unprocessable, "no_deletion_pending", "No deletion is pending."}}

  # ------------------------------------------------------------------ last known location (§8.2)

  @last_location_every_s 600
  @last_location_keep_s 7 * 86_400

  @doc """
  Stores the last known location sent by the open app. Only when the user shares it with at
  least one trusted contact, or with a missed daily check-in (else `422 location_sharing_off`), and at most every 10 minutes
  (a newer call within that window is accepted but not stored: `{:ok, false}`).
  """
  def put_last_location(%User{} = user, params) do
    sharing? =
      Repo.exists?(
        from c in SosBharat.Safety.EmergencyContact,
          where: c.user_id == ^user.id and c.share_last_location and c.can_raise_sos
      ) or
        Repo.exists?(
          from s in SosBharat.Care.CheckinSchedule,
            where: s.user_id == ^user.id and s.enabled and s.share_last_location
        )

    now = Clock.now()

    cond do
      not sharing? ->
        {:error,
         {:unprocessable, "location_sharing_off",
          "No trusted contact can see your last known location."}}

      user.last_location_at && DateTime.diff(now, user.last_location_at) < @last_location_every_s ->
        {:ok, false}

      true ->
        with {:ok, geo} <- last_location_geo(params),
             {:ok, acc} <- accuracy(params["accuracy_m"]) do
          user
          |> Ecto.Changeset.change(
            last_location: geo,
            last_location_at: now,
            last_location_accuracy_m: acc
          )
          |> Repo.update!()

          {:ok, true}
        end
    end
  end

  defp last_location_geo(params) do
    case SosBharat.Geo.parse(params) do
      {:ok, g} -> {:ok, g}
      _ -> {:error, {:validation, %{lat: ["lat and lng are required and must be valid"]}}}
    end
  end

  defp accuracy(nil), do: {:ok, nil}
  defp accuracy(n) when is_number(n) and n >= 0 and n < 100_000, do: {:ok, n * 1.0}
  defp accuracy(_), do: {:error, {:validation, %{accuracy_m: ["must be a number of metres"]}}}

  @doc "Clears last known locations not updated for 7 days (daily job)."
  def purge_last_locations(now \\ Clock.now()) do
    cutoff = DateTime.add(now, -@last_location_keep_s)

    {n, _} =
      from(u in User, where: not is_nil(u.last_location) and u.last_location_at < ^cutoff)
      |> Repo.update_all(
        set: [last_location: nil, last_location_at: nil, last_location_accuracy_m: nil]
      )

    {:ok, n}
  end

  @doc "Deletes accounts whose grace period is over. Called by the daily Oban job."
  def purge_deleted_users(now \\ Clock.now()) do
    ids =
      from(u in User,
        where: u.status == "delete_requested" and u.delete_after <= ^now,
        select: u.id
      )
      |> Repo.all()

    Enum.each(ids, &purge_user/1)
    {:ok, length(ids)}
  end

  @doc """
  Deletes a user and everything that cascades (contacts, places, SOS events and trails, posts,
  devices, tokens). Uploaded files are removed from storage. The audit log keeps only ids.
  """
  def purge_user(id) do
    case Repo.get(User, id) do
      nil ->
        :ok

      user ->
        keys =
          Repo.all(from u in SosBharat.Media.Upload, where: u.user_id == ^id, select: u.key)

        Repo.delete!(user)
        storage = SosBharat.Media.Storage.impl()
        Enum.each(keys, &storage.delete/1)
        AuditLog.record(:system, "account.purged", {:user, id})
        :ok
    end
  end
end
