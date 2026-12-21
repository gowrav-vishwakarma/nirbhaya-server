defmodule SosBharat.Accounts.Tokens do
  @moduledoc """
  Access tokens (HS256 JWT, 15 min). App and admin tokens use different audiences, so an app
  token never passes the admin check (and vice versa).
  """

  @issuer "sosbharat"
  @app_aud "sosbharat-app"
  @admin_aud "sosbharat-admin"

  defp config, do: Application.fetch_env!(:sos_bharat, :auth)
  # The algorithm is pinned: Joken.verify only accepts tokens signed with this signer's alg.
  defp signer(:app), do: Joken.Signer.create("HS256", config()[:jwt_secret])
  defp signer(:admin), do: Joken.Signer.create("HS256", config()[:admin_jwt_secret])

  def access_ttl, do: config()[:access_ttl_s]
  def refresh_ttl, do: config()[:refresh_ttl_s]

  @spec sign_access(integer(), integer() | nil) :: String.t()
  def sign_access(user_id, device_id) do
    sign(
      :app,
      %{"sub" => to_string(user_id), "did" => device_id, "aud" => @app_aud},
      access_ttl()
    )
  end

  def sign_admin(admin_id) do
    sign(
      :admin,
      %{"sub" => to_string(admin_id), "aud" => @admin_aud},
      config()[:admin_access_ttl_s]
    )
  end

  defp sign(kind, claims, ttl) do
    now = System.system_time(:second)

    claims =
      Map.merge(claims, %{
        "iss" => @issuer,
        "iat" => now,
        "nbf" => now - 5,
        "exp" => now + ttl,
        "jti" => Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)
      })

    {:ok, token, _} = Joken.encode_and_sign(claims, signer(kind))
    token
  end

  @spec verify_access(String.t()) ::
          {:ok, %{user_id: integer(), device_id: integer() | nil}} | :error
  def verify_access(token) do
    with {:ok, %{"sub" => sub} = claims} <- verify(token, :app, @app_aud),
         {id, ""} <- Integer.parse(sub) do
      {:ok, %{user_id: id, device_id: claims["did"]}}
    else
      _ -> :error
    end
  end

  def verify_admin(token) do
    with {:ok, %{"sub" => sub}} <- verify(token, :admin, @admin_aud),
         {id, ""} <- Integer.parse(sub) do
      {:ok, id}
    else
      _ -> :error
    end
  end

  defp verify(token, kind, aud) when is_binary(token) do
    now = System.system_time(:second)

    case Joken.verify(token, signer(kind)) do
      {:ok, %{"aud" => ^aud, "iss" => @issuer, "exp" => exp, "nbf" => nbf} = claims}
      when is_integer(exp) and exp > now and is_integer(nbf) and nbf <= now ->
        {:ok, claims}

      _ ->
        :error
    end
  end

  defp verify(_, _, _), do: :error

  @doc "A new random refresh token and its hash."
  def new_refresh do
    token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    {token, hash(token)}
  end

  @doc "HMAC-SHA256 of a refresh token with the server pepper (what is stored)."
  def hash(token), do: :crypto.mac(:hmac, :sha256, config()[:refresh_pepper], token)

  @rotation_grace_s 30

  @doc """
  True when `row` (a user or admin refresh token row) was replaced by rotation less than
  #{@rotation_grace_s} s ago. A second use in that window is a parallel or retried refresh (two
  tabs, a response lost on a weak network), not theft. Logout and admin revocation leave
  `replaced_by_id` empty, so they never qualify.
  """
  def within_rotation_grace?(row, now) do
    not is_nil(row.revoked_at) and not is_nil(row.replaced_by_id) and
      DateTime.diff(now, row.revoked_at) <= @rotation_grace_s
  end
end
