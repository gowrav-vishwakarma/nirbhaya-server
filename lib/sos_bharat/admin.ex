defmodule SosBharat.Admin do
  @moduledoc """
  Admin accounts, roles/permissions, admin sessions (access JWT + rotating refresh cookie,
  optional TOTP, lockout) and the admin-only operations of docs/api.md §2.12.
  """
  import Ecto.Query
  alias SosBharat.{AuditLog, Clock, Notifications, Pagination, RateLimit, Repo, Settings}
  alias SosBharat.Accounts.{Device, User}
  alias SosBharat.Accounts.Tokens
  alias SosBharat.Admin.{AdminUser, RefreshToken, Role, RolePermission}
  alias SosBharat.Community.{Post, PostReport}
  alias SosBharat.Safety.{EmergencyContact, Place, SosAlert, SosEvent, SosFeedback, SosLocation}
  alias SosBharat.Moderation.{Grant, Scope}

  @permissions ~w(stats.read sos.read sos.manage sos.watch users.read users.write users.block
    users.delete posts.read posts.moderate news.read news.write rewards.read rewards.write
    feedback.read config.read config.write admins.manage audit.read notify.send shops.read
    shops.moderate care.read care.investigate moderators.manage)

  @max_failed_logins 5
  @lockout_s 15 * 60
  @refresh_ttl_s 7 * 24 * 3600
  @setup_ttl_s 72 * 3600

  def permissions, do: @permissions

  # ------------------------------------------------------------------ auth

  def get_admin(id), do: Repo.get(AdminUser, id) |> Repo.preload(:role)

  @doc "Permission strings of an admin (`super_admin` has all)."
  def permissions_of(%AdminUser{role: %Role{name: "super_admin"}}), do: @permissions

  def permissions_of(%AdminUser{role_id: nil}), do: []

  def permissions_of(%AdminUser{role_id: rid}) do
    Repo.all(from p in RolePermission, where: p.role_id == ^rid, select: p.permission)
  end

  def can?(%AdminUser{} = a, permission), do: permission in permissions_of(a)

  def login(params, ip) do
    email = params["email"] |> to_string() |> String.trim() |> String.downcase()

    with :ok <- RateLimit.check(:admin_login, "#{ip}|#{email}") do
      admin =
        Repo.one(
          from a in AdminUser, where: fragment("lower(?)", a.email) == ^email, preload: :role
        )

      now = Clock.now()

      cond do
        is_nil(admin) ->
          Bcrypt.no_user_verify()
          invalid_login()

        admin.locked_until && DateTime.compare(admin.locked_until, now) == :gt ->
          {:error, {:locked, DateTime.diff(admin.locked_until, now)}}

        admin.status != "active" or is_nil(admin.password_hash) or
            not Bcrypt.verify_pass(to_string(params["password"]), admin.password_hash) ->
          if admin.status == "active", do: record_failure(admin, ip)
          invalid_login()

        admin.totp_enabled and not valid_totp?(admin, params["totp_code"]) ->
          record_failure(admin, ip)

          {:error,
           {:unauthorized, if(params["totp_code"], do: "totp_invalid", else: "totp_required")}}

        true ->
          admin =
            admin
            |> Ecto.Changeset.change(failed_logins: 0, locked_until: nil, last_login_at: now)
            |> Repo.update!()

          AuditLog.record({:admin, admin.id}, "admin.login", nil, %{}, ip)
          {:ok, issue_session(admin)}
      end
    end
  end

  defp invalid_login, do: {:error, {:unauthorized, "invalid_credentials"}}

  defp record_failure(admin, ip) do
    failed = admin.failed_logins + 1

    locked =
      if failed >= @max_failed_logins, do: DateTime.add(Clock.now(), @lockout_s), else: nil

    admin
    |> Ecto.Changeset.change(failed_logins: if(locked, do: 0, else: failed), locked_until: locked)
    |> Repo.update!()

    AuditLog.record(
      {:admin, admin.id},
      "admin.login_failed",
      nil,
      %{locked: not is_nil(locked)},
      ip
    )
  end

  defp issue_session(%AdminUser{} = admin, family \\ Ecto.UUID.generate()) do
    {refresh, row} = insert_refresh(admin.id, family)

    %{
      access_token: Tokens.sign_admin(admin.id),
      expires_in: Application.fetch_env!(:sos_bharat, :auth)[:admin_access_ttl_s],
      refresh_token: refresh,
      refresh_expires_at: row.expires_at,
      admin: admin,
      permissions: permissions_of(admin)
    }
  end

  defp insert_refresh(admin_id, family) do
    {token, hash} = Tokens.new_refresh()

    row =
      Repo.insert!(%RefreshToken{
        admin_id: admin_id,
        token_hash: hash,
        family_id: family,
        expires_at: DateTime.add(Clock.now(), @refresh_ttl_s)
      })

    {token, row}
  end

  def refresh(token) when is_binary(token) do
    now = Clock.now()

    Repo.transaction(fn ->
      row =
        Repo.one(
          from t in RefreshToken, where: t.token_hash == ^Tokens.hash(token), lock: "FOR UPDATE"
        )

      cond do
        is_nil(row) or DateTime.compare(row.expires_at, now) != :gt ->
          Repo.rollback(:unauthorized)

        Tokens.within_rotation_grace?(row, now) ->
          # A parallel or retried refresh (two tabs, a lost response): a new sibling session in
          # the same family instead of treating it as theft.
          admin = get_admin(row.admin_id)
          if admin.status != "active", do: Repo.rollback(:unauthorized)
          issue_session(admin, row.family_id)

        row.revoked_at ->
          from(t in RefreshToken, where: t.family_id == ^row.family_id and is_nil(t.revoked_at))
          |> Repo.update_all(set: [revoked_at: now])

          {:reused, row.admin_id}

        true ->
          admin = get_admin(row.admin_id)
          if admin.status != "active", do: Repo.rollback(:unauthorized)
          session = issue_session(admin, row.family_id)
          new_row = Repo.get_by!(RefreshToken, token_hash: Tokens.hash(session.refresh_token))

          row
          |> Ecto.Changeset.change(revoked_at: now, replaced_by_id: new_row.id)
          |> Repo.update!()

          session
      end
    end)
    |> case do
      {:ok, {:reused, admin_id}} ->
        AuditLog.record({:admin, admin_id}, "admin.refresh_reuse")
        {:error, :unauthorized}

      {:ok, session} ->
        {:ok, session}

      {:error, _} ->
        {:error, :unauthorized}
    end
  end

  def refresh(_), do: {:error, :unauthorized}

  def logout(token) when is_binary(token) do
    case Repo.get_by(RefreshToken, token_hash: Tokens.hash(token)) do
      nil ->
        :ok

      row ->
        from(t in RefreshToken, where: t.family_id == ^row.family_id and is_nil(t.revoked_at))
        |> Repo.update_all(set: [revoked_at: Clock.now()])

        :ok
    end
  end

  def logout(_), do: :ok

  def update_me(%AdminUser{} = a, attrs),
    do: a |> AdminUser.changeset(Map.take(attrs, ["name", "phone"])) |> Repo.update()

  def change_password(%AdminUser{} = a, params) do
    if a.password_hash &&
         Bcrypt.verify_pass(to_string(params["current_password"]), a.password_hash) do
      with {:ok, a} <-
             a
             |> AdminUser.password_changeset(%{"password" => params["new_password"]})
             |> Repo.update() do
        revoke_admin_sessions(a.id)
        AuditLog.record({:admin, a.id}, "admin.password_changed")
        {:ok, a}
      end
    else
      {:error, {:unprocessable, "wrong_password", "The current password is wrong."}}
    end
  end

  defp revoke_admin_sessions(admin_id) do
    from(t in RefreshToken, where: t.admin_id == ^admin_id and is_nil(t.revoked_at))
    |> Repo.update_all(set: [revoked_at: Clock.now()])
  end

  @doc "Accepts a one-time setup link token and sets the password."
  def complete_setup(token, password) when is_binary(token) do
    now = Clock.now()

    case Repo.get_by(AdminUser, setup_token_hash: Tokens.hash(token)) do
      %AdminUser{setup_expires_at: exp} = a when not is_nil(exp) ->
        if DateTime.compare(exp, now) == :gt do
          a
          |> AdminUser.password_changeset(%{"password" => password})
          |> Ecto.Changeset.change(setup_token_hash: nil, setup_expires_at: nil)
          |> Repo.update()
          |> tap(fn
            {:ok, _} -> AuditLog.record({:admin, a.id}, "admin.setup_completed")
            _ -> :ok
          end)
        else
          {:error, {:unprocessable, "setup_expired", "This setup link has expired."}}
        end

      _ ->
        {:error, :not_found}
    end
  end

  def complete_setup(_, _), do: {:error, :not_found}

  # ------------------------------------------------------------------ TOTP

  defp totp_key do
    :crypto.hash(:sha256, Application.fetch_env!(:sos_bharat, :auth)[:totp_key])
  end

  @doc false
  def encrypt_totp_secret(secret), do: encrypt(secret)

  defp encrypt(secret) do
    iv = :crypto.strong_rand_bytes(12)
    {ct, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, totp_key(), iv, secret, "totp", true)
    iv <> tag <> ct
  end

  defp decrypt(<<iv::binary-12, tag::binary-16, ct::binary>>),
    do: :crypto.crypto_one_time_aead(:aes_256_gcm, totp_key(), iv, ct, "totp", tag, false)

  defp decrypt(_), do: :error

  defp valid_totp?(%AdminUser{totp_secret_enc: enc}, code)
       when is_binary(code) and is_binary(enc) do
    case decrypt(enc) do
      secret when is_binary(secret) ->
        NimbleTOTP.valid?(secret, code) or
          NimbleTOTP.valid?(secret, code, time: System.os_time(:second) - 30)

      _ ->
        false
    end
  end

  defp valid_totp?(_, _), do: false

  @doc "`setup` returns a new secret (otpauth URI); `confirm` with a code turns it on; `disable` with a code turns it off."
  def totp(%AdminUser{} = a, %{"action" => "setup"}) do
    secret = NimbleTOTP.secret()

    a
    |> Ecto.Changeset.change(totp_secret_enc: encrypt(secret), totp_enabled: false)
    |> Repo.update!()

    uri = NimbleTOTP.otpauth_uri("SOS Bharat Admin:#{a.email}", secret, issuer: "SOS Bharat")
    {:ok, %{otpauth_uri: uri, secret: Base.encode32(secret, padding: false)}}
  end

  def totp(%AdminUser{} = a, %{"action" => action, "code" => code})
      when action in ["confirm", "disable"] do
    if valid_totp?(a, code) do
      enabled = action == "confirm"

      changes =
        if enabled, do: [totp_enabled: true], else: [totp_enabled: false, totp_secret_enc: nil]

      a |> Ecto.Changeset.change(changes) |> Repo.update!()
      AuditLog.record({:admin, a.id}, "admin.totp_#{action}")
      {:ok, %{totp_enabled: enabled}}
    else
      {:error, {:unprocessable, "totp_invalid", "The code is not valid."}}
    end
  end

  def totp(_a, _),
    do:
      {:error,
       {:validation, %{action: ["must be setup, confirm (with code) or disable (with code)"]}}}

  # ------------------------------------------------------------------ admins & roles

  def list_admins, do: Repo.all(from a in AdminUser, order_by: a.id, preload: [:role, :grants])

  @doc "First super admin of an installation (release task / seeds). Returns a setup link."
  def bootstrap_admin(email, name) do
    role =
      Repo.get_by(Role, name: "super_admin") ||
        Repo.insert!(%Role{name: "super_admin"})

    create_admin(:system, %{"email" => email, "name" => name, "role_id" => role.id})
  end

  def create_admin(actor, params) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    Repo.transaction(fn ->
      with {:ok, a} <-
             %AdminUser{
               setup_token_hash: Tokens.hash(token),
               setup_expires_at: DateTime.add(Clock.now(), @setup_ttl_s)
             }
             |> AdminUser.changeset(params)
             |> Repo.insert(),
           :ok <- put_areas(a, params, audit_actor(actor)) do
        a
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, a} ->
        AuditLog.record(audit_actor(actor), "admin.created", {:admin, a.id}, areas_meta(params))
        base = Application.get_env(:sos_bharat, :admin_app_url, "http://localhost:9100")
        {:ok, Repo.preload(a, [:role, :grants]), "#{base}/#/setup?token=#{token}"}

      error ->
        error
    end
  end

  # An admin's areas (api.md §2.12a, docs/moderation.md): replaced as a whole when `areas` is given.
  defp put_areas(%AdminUser{} = a, %{"areas" => areas}, actor) when is_list(areas) do
    if length(areas) > 20 do
      {:error, {:validation, %{areas: ["at most 20 areas"]}}}
    else
      granted_by = with {:admin, id} <- actor, do: id

      changesets =
        Enum.map(areas, fn attrs ->
          %Grant{admin_id: a.id, granted_by_admin_id: granted_by, source: "appointed"}
          |> Grant.admin_area_changeset(attrs)
        end)

      case Enum.find(changesets, &(not &1.valid?)) do
        nil ->
          Repo.delete_all(from g in Grant, where: g.admin_id == ^a.id)
          Enum.each(changesets, &Repo.insert!/1)
          :ok

        bad ->
          {:error, bad}
      end
    end
  end

  defp put_areas(_a, %{"areas" => _}, _actor),
    do: {:error, {:validation, %{areas: ["must be a list"]}}}

  defp put_areas(_a, _params, _actor), do: :ok

  defp areas_meta(params) do
    params
    |> Map.take(["scope", "areas"])
    |> Map.update("areas", nil, fn
      areas when is_list(areas) -> Enum.map(areas, &(&1["label"] || &1["kind"]))
      other -> other
    end)
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end

  defp audit_actor(%AdminUser{id: id}), do: {:admin, id}
  defp audit_actor(:system), do: :system

  def update_admin(%AdminUser{} = actor, %AdminUser{} = a, params) do
    if a.id == actor.id and Map.has_key?(params, "status") do
      {:error, {:unprocessable, "self_change", "You can't disable yourself."}}
    else
      Repo.transaction(fn ->
        with {:ok, a} <- a |> AdminUser.changeset(Map.drop(params, ["email"])) |> Repo.update(),
             :ok <- put_areas(a, params, {:admin, actor.id}) do
          a
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
      |> case do
        {:ok, a} ->
          if a.status == "disabled", do: revoke_admin_sessions(a.id)

          AuditLog.record(
            {:admin, actor.id},
            "admin.updated",
            {:admin, a.id},
            params |> Map.take(["status", "role_id", "name"]) |> Map.merge(areas_meta(params))
          )

          {:ok, Repo.preload(a, [:role, :grants], force: true)}

        error ->
          error
      end
    end
  end

  def delete_admin(%AdminUser{id: id}, %AdminUser{id: id}),
    do: {:error, {:unprocessable, "self_change", "You can't delete yourself."}}

  def delete_admin(actor, a) do
    Repo.delete!(a)
    AuditLog.record({:admin, actor.id}, "admin.deleted", {:admin, a.id})
    :ok
  end

  def list_roles do
    Repo.all(from r in Role, order_by: r.id, preload: :role_permissions)
  end

  def get_role(id), do: Repo.get(Role, id) |> Repo.preload(:role_permissions)

  def save_role(actor, %Role{} = role, params) do
    perms = params["permissions"]

    cond do
      role.name == "super_admin" ->
        {:error, {:unprocessable, "protected_role", "super_admin can't be changed."}}

      not is_nil(perms) and not (is_list(perms) and Enum.all?(perms, &(&1 in @permissions))) ->
        {:error, {:validation, %{permissions: ["contains unknown permissions"]}}}

      true ->
        Repo.transaction(fn ->
          role =
            case role |> Role.changeset(params) |> Repo.insert_or_update() do
              {:ok, r} -> r
              {:error, cs} -> Repo.rollback(cs)
            end

          if perms do
            from(p in RolePermission, where: p.role_id == ^role.id) |> Repo.delete_all()
            now = Clock.now()

            Repo.insert_all(
              RolePermission,
              Enum.map(Enum.uniq(perms), &%{role_id: role.id, permission: &1, inserted_at: now})
            )
          end

          AuditLog.record({:admin, actor.id}, "admin.role_saved", {:role, role.id}, %{
            permissions: perms
          })

          Repo.preload(role, :role_permissions, force: true)
        end)
    end
  end

  def delete_role(actor, %Role{} = role) do
    if role.name == "super_admin" do
      {:error, {:unprocessable, "protected_role", "super_admin can't be deleted."}}
    else
      Repo.delete!(role)
      AuditLog.record({:admin, actor.id}, "admin.role_deleted", {:role, role.id})
      :ok
    end
  end

  # ------------------------------------------------------------------ users

  def list_users(params, admin \\ nil),
    do: params |> users_query() |> Scope.apply(:users, admin) |> Pagination.by_id_desc(params)

  @doc false
  def users_query(params) do
    q = from(u in User)

    q =
      Enum.reduce(~w(status role city state)a, q, fn field, q ->
        case params[Atom.to_string(field)] do
          v when is_binary(v) and v != "" ->
            if field in [:city, :state],
              do: where(q, [u], fragment("lower(?)", field(u, ^field)) == ^String.downcase(v)),
              else: where(q, [u], field(u, ^field) == ^v)

          _ ->
            q
        end
      end)

    q =
      Enum.reduce(~w(is_volunteer is_ambassador)a, q, fn key, q ->
        case params[Atom.to_string(key)] do
          v when v in ["true", "false"] -> where(q, [u], field(u, ^key) == ^(v == "true"))
          _ -> q
        end
      end)

    case params["q"] do
      v when is_binary(v) and v != "" ->
        term = String.replace(v, ~r/[%_\\]/, "")
        digits = String.replace(term, ~r/\D/, "")

        if digits != "" and digits == String.replace(term, ~r/[\s+]/, ""),
          do: where(q, [u], like(u.phone, ^"%#{digits}")),
          else: where(q, [u], ilike(u.name, ^"%#{term}%"))

      _ ->
        q
    end
  end

  def user_detail(id) do
    case Repo.get(User, id) do
      nil ->
        {:error, :not_found}

      u ->
        {:ok,
         %{
           user: u,
           devices:
             Repo.all(
               from d in Device, where: d.user_id == ^u.id, order_by: [desc: d.last_seen_at]
             ),
           contacts: Repo.all(from c in EmergencyContact, where: c.user_id == ^u.id),
           places: Repo.all(from p in Place, where: p.user_id == ^u.id),
           sos_events:
             Repo.all(
               from e in SosEvent, where: e.user_id == ^u.id, order_by: [desc: e.id], limit: 50
             ),
           posts:
             Repo.all(
               from p in Post, where: p.user_id == ^u.id, order_by: [desc: p.id], limit: 50
             ),
           points: SosBharat.Rewards.my_points(u),
           referrals:
             Repo.all(
               from r in SosBharat.Accounts.Referral,
                 join: x in User,
                 on: x.id == r.referred_id,
                 where: r.referrer_id == ^u.id,
                 select: %{id: x.id, name: x.name, at: r.inserted_at}
             )
         }}
    end
  end

  def update_user(actor, %User{} = u, params) do
    cs =
      u
      |> User.admin_changeset(Map.drop(params, ["status"]))
      |> Ecto.Changeset.cast(params, [:name, :city, :state, :is_ambassador])
      |> Ecto.Changeset.validate_length(:name, max: 100)
      |> User.validate_place()

    cs =
      case Ecto.Changeset.get_change(cs, :is_ambassador) do
        true -> Ecto.Changeset.put_change(cs, :ambassador_since, Clock.now())
        false -> Ecto.Changeset.put_change(cs, :ambassador_since, nil)
        nil -> cs
      end

    with {:ok, u} <- Repo.update(cs) do
      if u.is_ambassador and Map.get(cs.changes, :is_ambassador),
        do: SosBharat.Rewards.award(u.id, "become_ambassador")

      AuditLog.record({:admin, actor.id}, "user.updated", {:user, u.id}, Map.drop(params, ["id"]))
      {:ok, u}
    end
  end

  def block_user(actor, %User{} = u, reason) do
    u = u |> Ecto.Changeset.change(status: "blocked") |> Repo.update!()
    revoke_user_sessions(u.id)
    AuditLog.record({:admin, actor.id}, "user.blocked", {:user, u.id}, %{reason: reason})
    {:ok, u}
  end

  def unblock_user(actor, %User{} = u, reason) do
    u = u |> Ecto.Changeset.change(status: "active") |> Repo.update!()
    AuditLog.record({:admin, actor.id}, "user.unblocked", {:user, u.id}, %{reason: reason})
    {:ok, u}
  end

  def logout_user_everywhere(actor, %User{} = u) do
    revoke_user_sessions(u.id)
    AuditLog.record({:admin, actor.id}, "user.logout_all", {:user, u.id})
    :ok
  end

  defp revoke_user_sessions(user_id) do
    from(t in SosBharat.Accounts.RefreshToken,
      where: t.user_id == ^user_id and is_nil(t.revoked_at)
    )
    |> Repo.update_all(set: [revoked_at: Clock.now()])

    from(d in Device, where: d.user_id == ^user_id) |> Repo.update_all(set: [push_token: nil])
    SosBharatWeb.Endpoint.broadcast("user_socket:#{user_id}", "disconnect", %{})
  end

  def delete_user(actor, %User{} = u, reason) do
    AuditLog.record({:admin, actor.id}, "user.deleted", {:user, u.id}, %{reason: reason})
    revoke_user_sessions(u.id)
    Oban.insert(SosBharat.Accounts.Workers.PurgeDeletedUsers.new(%{"user_id" => u.id}))
  end

  # ------------------------------------------------------------------ posts & reports

  def list_posts(params, admin \\ nil) do
    q = from(p in Post, preload: [:user])
    q = if s = blank(params["status"]), do: where(q, [p], p.status == ^s), else: q
    q = if k = blank(params["kind"]), do: where(q, [p], p.kind == ^k), else: q
    q = if params["reported"] == "true", do: where(q, [p], p.reports_count > 0), else: q

    q =
      if c = blank(params["category"]),
        do: where(q, [p], fragment("?->>'category' = ?", p.details, ^c)),
        else: q

    q =
      case blank(params["user_id"]) && Integer.parse(params["user_id"]) do
        {id, ""} -> where(q, [p], p.user_id == ^id)
        _ -> q
      end

    q =
      case blank(params["q"]) do
        nil ->
          q

        term ->
          where(q, [p], fragment("? @@ plainto_tsquery('simple', sb_norm(?))", p.search, ^term))
      end

    q |> Scope.apply(:posts, admin) |> Pagination.by_id_desc(params)
  end

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v) when is_binary(v), do: v
  defp blank(_), do: nil

  def moderate_post(actor, %Post{} = p, params) do
    with {:ok, p} <- p |> Post.admin_changeset(params) |> Repo.update() do
      AuditLog.record(
        {:admin, actor.id},
        "post.moderated",
        {:post, p.id},
        Map.take(params, ["status", "priority", "reason"])
      )

      {:ok, Repo.preload(p, :user)}
    end
  end

  def list_reports(params, admin \\ nil) do
    q = from(r in PostReport, preload: [post: :user, reporter: []])
    q = if s = blank(params["status"]), do: where(q, [r], r.status == ^s), else: q

    # Sent up by a community moderator (docs/moderation.md).
    q =
      if params["escalated"] in ["true", true],
        do: where(q, [r], not is_nil(r.escalated_at)),
        else: q

    q |> Scope.apply(:reports, admin) |> Pagination.by_id_desc(params)
  end

  def resolve_report(actor, id, action) when action in ["dismiss", "hide_post", "block_user"] do
    case Repo.get(PostReport, id) |> Repo.preload(:post) do
      %PostReport{status: "open"} = r ->
        do_resolve_report(actor, r, action)

      %PostReport{} ->
        {:error, {:conflict, "already_resolved", "This report is already resolved."}}

      nil ->
        {:error, :not_found}
    end
  end

  def resolve_report(_a, _id, _),
    do: {:error, {:validation, %{action: ["must be dismiss, hide_post or block_user"]}}}

  defp do_resolve_report(actor, r, action) do
    Repo.transaction(fn ->
      if action in ["hide_post", "block_user"] do
        r.post |> Ecto.Changeset.change(status: "hidden") |> Repo.update!()
      end

      if action == "block_user",
        do: block_user(actor, Repo.get!(User, r.post.user_id), "report #{r.id}")

      r =
        r
        |> Ecto.Changeset.change(
          status: "resolved",
          resolution: action,
          resolved_by_id: actor.id,
          resolved_at: Clock.now()
        )
        |> Repo.update!()

      AuditLog.record({:admin, actor.id}, "report.resolved", {:post_report, r.id}, %{
        action: action
      })

      r
    end)
  end

  # ------------------------------------------------------------------ SOS

  def list_sos(params, admin \\ nil),
    do: params |> sos_query() |> Scope.apply(:sos, admin) |> Pagination.by_id_desc(params)

  @doc false
  def sos_query(params) do
    q = from(e in SosEvent, preload: [:user, :raised_by])
    q = if s = blank(params["status"]), do: where(q, [e], e.status == ^s), else: q

    # §8.5: remote SOS (raised by a trusted contact) or not.
    q =
      case params["remote"] do
        "true" -> where(q, [e], not is_nil(e.raised_by_id))
        "false" -> where(q, [e], is_nil(e.raised_by_id))
        _ -> q
      end

    q =
      case blank(params["user_id"]) && Integer.parse(params["user_id"]) do
        {id, ""} -> where(q, [e], e.user_id == ^id)
        _ -> q
      end

    date_range(q, params)
  end

  defp date_range(q, params) do
    q =
      case parse_dt(params["from"]) do
        nil -> q
        from -> where(q, [r], r.inserted_at >= ^from)
      end

    case parse_dt(params["to"]) do
      nil -> q
      to -> where(q, [r], r.inserted_at < ^to)
    end
  end

  defp parse_dt(nil), do: nil

  defp parse_dt(s) when is_binary(s) do
    case DateTime.from_iso8601(s) do
      {:ok, dt, _} ->
        dt

      _ ->
        case Date.from_iso8601(s) do
          {:ok, d} -> SosBharat.Clock.ist_day_start_utc(d)
          _ -> nil
        end
    end
  end

  def sos_detail(id) do
    case SosBharat.Safety.Sos.get(id) do
      nil ->
        {:error, :not_found}

      e ->
        details = SosBharat.Safety.Sos.details(e)

        {:ok,
         Map.merge(details, %{
           timeline:
             Repo.all(
               from a in AuditLog,
                 where: a.target_type == "sos_event" and a.target_id == ^e.id,
                 order_by: a.id
             ),
           trail:
             Repo.all(
               from l in SosLocation, where: l.sos_event_id == ^e.id, order_by: l.recorded_at
             ),
           alerts:
             Repo.all(
               from a in SosAlert,
                 where: a.sos_event_id == ^e.id,
                 order_by: a.id,
                 preload: :recipient
             ),
           feedback: Repo.all(from f in SosFeedback, where: f.sos_event_id == ^e.id),
           recording_url:
             e.recording_key && SosBharat.Media.Storage.impl().presign_get(e.recording_key)
         })}
    end
  end

  # ------------------------------------------------------------------ config

  @config_schema %{
    "sos.cancel_seconds" => {:integer, 0, 60},
    "sos.volunteer_delay_seconds" => {:integer, 30, 1800},
    "sos.nearby_radius_m" => {:integer, 100, 10_000},
    "sos.wider_radius_factor" => {:number, 1, 10},
    "sos.auto_resolve_hours" => {:integer, 1, 168},
    "retention.sos_location_days" => {:integer, 1, 3650},
    "app.version.latest" => :version,
    "app.version.minimum" => :version,
    "app.version.force_update" => :boolean,
    "app.version.store_urls" => :url_map,
    "review_accounts" => :review_accounts,
    "maps.tile_url" => :url,
    "maps.attribution" => :string,
    "realtime.socket_url" => :ws_url,
    "web_push.vapid_public_key" => :string,
    "web_push.firebase_web" => :map,
    "news.sources" => :map,
    "feed.shuffle" => {:number, 0, 0.5},
    # Community moderators (docs/moderation.md §3–5); maps are merged over the defaults.
    "moderation.enabled" => :boolean,
    "moderation.show_badge" => :boolean,
    "moderation.auto_promote" => :boolean,
    "moderation.ranks" => :map,
    "moderation.thresholds" => :map,
    "moderation.auto_suspend" => :map,
    "moderation.max_reversal_rate" => {:number, 0, 1}
  }

  def config_schema, do: @config_schema

  def config_type("features." <> name) do
    if String.match?(name, ~r/^[a-z_]{2,40}$/), do: :boolean, else: nil
  end

  def config_type(key), do: Map.get(@config_schema, key)

  def list_config do
    stored = Settings.all() |> Map.new(&{&1.key, &1.value})

    keys =
      Map.keys(@config_schema) ++
        Enum.filter(Map.keys(stored), &String.starts_with?(&1, "features."))

    keys
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(&%{key: &1, value: Map.get(stored, &1), type: type_name(config_type(&1))})
  end

  defp type_name({t, min, max}), do: %{type: t, min: min, max: max}
  defp type_name(t), do: %{type: t}

  def put_config(actor, key, value) do
    case config_type(key) do
      nil ->
        {:error, {:validation, %{key: ["is not a known config key"]}}}

      type ->
        if valid_value?(type, value) do
          {:ok, _} = Settings.put(key, value)
          SosBharat.Cache.clear()
          AuditLog.record({:admin, actor.id}, "config.updated", nil, %{key: key, value: value})
          {:ok, %{key: key, value: value}}
        else
          {:error, {:validation, %{value: ["is not valid for #{key}"]}}}
        end
    end
  end

  defp valid_value?({:integer, min, max}, v), do: is_integer(v) and v >= min and v <= max
  defp valid_value?({:number, min, max}, v), do: is_number(v) and v >= min and v <= max
  defp valid_value?(:boolean, v), do: is_boolean(v)
  defp valid_value?(:string, v), do: is_binary(v) and String.length(v) <= 500
  defp valid_value?(:version, v), do: is_binary(v) and String.match?(v, ~r/^\d+\.\d+\.\d+$/)

  defp valid_value?(:url, v),
    do: is_binary(v) and String.match?(v, ~r{^https?://}) and String.length(v) <= 500

  defp valid_value?(:ws_url, v), do: is_binary(v) and String.match?(v, ~r{^wss?://[^\s]+$})

  defp valid_value?(:url_map, v),
    do:
      is_map(v) and
        Enum.all?(v, fn {k, u} -> k in ~w(android ios web) and valid_value?(:url, u) end)

  defp valid_value?(:map, v), do: is_map(v)

  defp valid_value?(:review_accounts, v) do
    is_list(v) and
      Enum.all?(v, fn
        %{"phone" => p, "code" => c} ->
          match?({:ok, ^p}, SosBharat.Phone.normalize(p)) and is_binary(c) and
            String.match?(c, ~r/^\d{6}$/)

        _ ->
          false
      end)
  end

  # ------------------------------------------------------------------ misc lists

  def list_audit(params, admin \\ nil) do
    q = from(a in AuditLog)

    # §2.12a: area admins see only their own actions.
    q =
      case admin do
        %AdminUser{scope: "area", id: id} ->
          where(q, [a], a.actor_type == "admin" and a.actor_id == ^id)

        _ ->
          q
      end

    q =
      Enum.reduce(~w(actor_type action target_type)a, q, fn key, q ->
        case blank(params[Atom.to_string(key)]) do
          nil -> q
          v -> where(q, [a], field(a, ^key) == ^v)
        end
      end)

    q =
      Enum.reduce(~w(actor_id target_id)a, q, fn key, q ->
        name = Atom.to_string(key)

        case blank(params[name]) && Integer.parse(params[name]) do
          {id, ""} -> where(q, [a], field(a, ^key) == ^id)
          _ -> q
        end
      end)

    q |> date_range(params) |> Pagination.by_id_desc(params)
  end

  def list_suggestions(params) do
    q = from(s in SosBharat.Rewards.Suggestion, preload: :user)
    q = if t = blank(params["topic"]), do: where(q, [s], s.topic == ^t), else: q
    Pagination.by_id_desc(q, params)
  end

  def list_feedback(params, admin \\ nil) do
    q = from(f in SosFeedback, preload: [:giver, :receiver])

    q =
      if Scope.global?(admin || %AdminUser{}),
        do: q,
        else:
          where(
            q,
            [f],
            f.sos_event_id in subquery(
              from(e in SosEvent, select: e.id)
              |> Scope.apply(:sos, admin)
            )
          )

    q =
      case blank(params["rating_lte"]) && Integer.parse(params["rating_lte"]) do
        {n, ""} -> where(q, [f], f.rating <= ^n)
        _ -> q
      end

    Pagination.by_id_desc(q, params)
  end

  # ------------------------------------------------------------------ stats

  # $3/$4/$5: everything, or the scoped admin's district codes and states (Moderation.Scope).
  @in_range "($3::boolean OR x.district_code = ANY($4::int[]) OR x.state = ANY($5::text[]))"

  @series_sql """
  WITH days AS (
    SELECT generate_series($1::date, $2::date, interval '1 day')::date AS day
  )
  SELECT d.day,
    (SELECT count(*) FROM users x WHERE (x.inserted_at AT TIME ZONE 'Asia/Kolkata')::date = d.day
       AND #{@in_range}),
    (SELECT count(*) FROM activity_days a WHERE a.day = d.day
       AND ($3::boolean OR EXISTS (SELECT 1 FROM users x WHERE x.id = a.user_id AND #{@in_range}))),
    (SELECT count(*) FROM sos_events x WHERE (x.inserted_at AT TIME ZONE 'Asia/Kolkata')::date = d.day
       AND #{@in_range}),
    (SELECT count(*) FROM sos_events x WHERE x.status = 'resolved' AND (x.resolved_at AT TIME ZONE 'Asia/Kolkata')::date = d.day
       AND #{@in_range}),
    (SELECT count(*) FROM sos_events x WHERE x.status = 'cancelled' AND (x.cancelled_at AT TIME ZONE 'Asia/Kolkata')::date = d.day
       AND #{@in_range}),
    (SELECT count(*) FROM posts x WHERE (x.inserted_at AT TIME ZONE 'Asia/Kolkata')::date = d.day
       AND #{@in_range})
  FROM days d ORDER BY d.day
  """

  @median_sql """
  SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY secs) FROM (
    SELECT EXTRACT(EPOCH FROM (min(r.accepted_at) - x.inserted_at)) AS secs
    FROM sos_events x JOIN responders r ON r.sos_event_id = x.id
    WHERE (x.inserted_at AT TIME ZONE 'Asia/Kolkata')::date BETWEEN $1::date AND $2::date
      AND #{@in_range}
    GROUP BY x.id, x.inserted_at
  ) t
  """

  def stats(params, admin \\ nil) do
    to = parse_date(params["to"]) || Clock.today_ist()
    from = parse_date(params["from"]) || Date.add(to, -29)
    from = if Date.diff(to, from) > 366, do: Date.add(to, -366), else: from
    range = Scope.sql_params(admin)

    %{rows: rows} = Repo.query!(@series_sql, [from, to | range])
    %{rows: [[median]]} = Repo.query!(@median_sql, [from, to | range])

    series =
      Enum.map(rows, fn [day, signups, active, created, resolved, cancelled, posts] ->
        %{
          day: day,
          signups: signups,
          active_users: active,
          sos_created: created,
          sos_resolved: resolved,
          sos_cancelled: cancelled,
          posts: posts
        }
      end)

    totals =
      Map.merge(SosBharat.Safety.trust_stats(), %{
        posts:
          from(p in Post, where: p.status == "active")
          |> Scope.apply(:posts, admin)
          |> Repo.aggregate(:count),
        news: Repo.aggregate(SosBharat.News.Article, :count),
        sos_active:
          from(e in SosEvent, where: e.status in ["countdown", "active"])
          |> Scope.apply(:sos, admin)
          |> Repo.aggregate(:count)
      })

    %{from: from, to: to, totals: totals, median_first_accept_s: median, series: series}
  end

  defp parse_date(s) when is_binary(s) do
    case Date.from_iso8601(s) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp parse_date(_), do: nil

  @doc """
  §2.12a observer heatmap: SOS counts per cell (geohash-6, ~1 km), no single events. Grouping
  only; which SOS count is decided by district/state like everything else.
  `from`/`to` are IST days (default: the last 30).
  """
  def sos_heatmap(params, admin \\ nil) do
    to = parse_date(params["to"]) || Clock.today_ist()
    from = parse_date(params["from"]) || Date.add(to, -29)

    cells =
      from(e in SosEvent,
        where: not is_nil(e.cell),
        where:
          fragment("(? AT TIME ZONE 'Asia/Kolkata')::date", e.inserted_at) >= ^from and
            fragment("(? AT TIME ZONE 'Asia/Kolkata')::date", e.inserted_at) <= ^to,
        group_by: e.cell,
        select: %{geohash: e.cell, count: count(e.id)}
      )
      |> Scope.apply(:sos, admin)
      |> Repo.all()

    %{precision: 6, cells: cells}
  end

  # ------------------------------------------------------------------ broadcast

  def broadcast(actor, params) do
    title = params["title"]
    body = params["body"]
    audience = params["audience"] || %{}

    with true <-
           (is_binary(title) and String.length(title) in 1..100) ||
             {:error, {:validation, %{title: ["must be 1-100 characters"]}}},
         true <-
           (is_binary(body) and String.length(body) in 1..500) ||
             {:error, {:validation, %{body: ["must be 1-500 characters"]}}},
         {:ok, q} <- audience_query(audience) do
      # §2.12a: an area admin reaches only users in their area.
      ids = q |> Scope.apply(:users, actor) |> Repo.all()

      if params["dry_run"] == true do
        {:ok, %{audience: length(ids), sent: false}}
      else
        data = %{type: "notification", route: params["route"] || "/"}
        ids |> Enum.chunk_every(1000) |> Enum.each(&Notifications.push(&1, title, body, data))

        AuditLog.record({:admin, actor.id}, "notify.broadcast", nil, %{
          audience: audience,
          count: length(ids),
          title: title
        })

        {:ok, %{audience: length(ids), sent: true}}
      end
    end
  end

  defp audience_query(audience) do
    base = from(u in User, where: u.status == "active", select: u.id)

    case audience do
      %{"all" => true} ->
        {:ok, base}

      %{"city" => c} when is_binary(c) ->
        {:ok, where(base, [u], fragment("lower(?)", u.city) == ^String.downcase(c))}

      %{"state" => s} when is_binary(s) ->
        {:ok, where(base, [u], fragment("lower(?)", u.state) == ^String.downcase(s))}

      %{"user_ids" => ids} when is_list(ids) and length(ids) <= 10_000 ->
        {:ok, where(base, [u], u.id in ^Enum.filter(ids, &is_integer/1))}

      _ ->
        {:error,
         {:validation, %{audience: ["must be {all: true}, {city}, {state} or {user_ids}"]}}}
    end
  end
end
