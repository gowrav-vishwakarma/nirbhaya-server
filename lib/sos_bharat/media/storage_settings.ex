defmodule SosBharat.Media.StorageSettings do
  @moduledoc """
  Runtime storage profiles (docs/architecture.md, "Everything runtime-configurable").

  A profile is `%{name, provider ("local" | "s3"), endpoint, region, bucket, prefix, cdn_url,
  access_key, secret_key}`. Profiles live in system_config `storage.profiles` with the secret
  encrypted (`SosBharat.SecretBox`); `storage.active` names the one in use. Env vars (STORAGE,
  S3_*) only build the `"default"` profile used until an admin saves one with that name.

  `current/0` is read at call time and cached in ETS for a minute; every change clears it.
  """
  alias SosBharat.{Cache, Repo, SecretBox, SystemConfig}

  @profiles_key "storage.profiles"
  @active_key "storage.active"
  @migration_key "storage.migration"
  @cache_key {:storage, :current}
  @ttl :timer.minutes(1)

  @fields ~w(provider endpoint region bucket prefix cdn_url access_key)

  @doc "The active profile (with the decrypted secret; never send it to a client)."
  def current do
    Cache.fetch(@cache_key, @ttl, fn ->
      name = read(@active_key) || "default"
      profile(name) || env_default()
    end)
  end

  @doc "A stored profile by name (or the env default for `\"default\"`), or nil."
  def profile(name) do
    case Map.get(read(@profiles_key) || %{}, name) do
      %{} = stored -> decode(name, stored)
      nil when name == "default" -> env_default()
      nil -> nil
    end
  end

  def active_name, do: read(@active_key) || "default"

  @doc "All profiles, the env default included unless overridden."
  def profiles do
    stored = read(@profiles_key) || %{}
    decoded = Map.new(stored, fn {name, p} -> {name, decode(name, p)} end)
    Map.put_new(decoded, "default", env_default())
  end

  @doc "A profile as admins see it: every field but the secret, plus `has_secret`."
  def public(%{} = p) do
    p
    |> Map.take([:name, :provider, :endpoint, :region, :bucket, :prefix, :cdn_url, :access_key])
    |> Map.put(:has_secret, p[:secret_key] not in [nil, ""])
  end

  @doc """
  Validates `attrs` (string keys) into a profile named `name`, merged over the existing one: an
  omitted or empty `secret_key` keeps the stored secret. Doesn't save.
  """
  def build(name, attrs) do
    existing = profile(name) || %{}

    base =
      Map.take(existing, [:provider, :endpoint, :region, :bucket, :prefix, :cdn_url, :access_key])

    given =
      for f <- @fields, Map.has_key?(attrs, f), into: %{} do
        {String.to_existing_atom(f), blank(attrs[f])}
      end

    secret =
      case blank(attrs["secret_key"]) do
        nil -> existing[:secret_key]
        s -> s
      end

    p =
      base
      |> Map.merge(given)
      |> Map.merge(%{name: name, secret_key: secret})
      |> Map.update(:prefix, nil, &trim_prefix/1)
      |> Map.update(
        :cdn_url,
        nil,
        &if(is_binary(&1), do: String.trim_trailing(&1, "/"), else: &1)
      )
      |> default_cdn()

    case errors(p) do
      errs when errs == %{} -> {:ok, p}
      errs -> {:error, {:validation, errs}}
    end
  end

  # No CDN given: files are read from the bucket itself, or from this server's disk.
  defp default_cdn(%{cdn_url: url} = p) when is_binary(url), do: p

  defp default_cdn(%{provider: "s3", endpoint: e, bucket: b} = p)
       when is_binary(e) and is_binary(b),
       do: Map.put(p, :cdn_url, "#{String.trim_trailing(e, "/")}/#{b}")

  defp default_cdn(%{provider: "local"} = p) do
    base = Application.get_env(:sos_bharat, SosBharat.Media.Storage.Local, [])[:base_url]
    Map.put(p, :cdn_url, "#{base}/media")
  end

  defp default_cdn(p), do: p

  defp errors(p) do
    url? = &(is_binary(&1) and String.match?(&1, ~r{^https?://[^\s/]+}))

    [
      {:name, is_binary(p.name) and String.match?(p.name, ~r/^[a-z0-9_-]{1,40}$/),
       "must be 1-40 characters a-z, 0-9, _ or -"},
      {:provider, p[:provider] in ~w(local s3), "must be local or s3"},
      {:cdn_url, url?.(p[:cdn_url]), "must be an http(s) URL"},
      {:endpoint, p[:provider] != "s3" or url?.(p[:endpoint]), "must be an http(s) URL"},
      {:region, p[:provider] != "s3" or is_binary(p[:region]), "can't be blank"},
      {:bucket, p[:provider] != "s3" or is_binary(p[:bucket]), "can't be blank"},
      {:access_key, p[:provider] != "s3" or is_binary(p[:access_key]), "can't be blank"},
      {:secret_key, p[:provider] != "s3" or is_binary(p[:secret_key]), "can't be blank"}
    ]
    |> Enum.reject(fn {_f, ok?, _msg} -> ok? end)
    |> Map.new(fn {f, _ok, msg} -> {f, [msg]} end)
  end

  @doc "Saves a built profile (secret encrypted). `activate: true` also switches to it."
  def save(%{name: name} = p, opts \\ []) do
    stored = read(@profiles_key) || %{}
    write(@profiles_key, Map.put(stored, name, encode(p)))
    if opts[:activate], do: write(@active_key, name)
    invalidate()
    :ok
  end

  @doc "Switches the active profile (after a migration, or for a fresh setup)."
  def activate(name) do
    write(@active_key, name)
    invalidate()
    :ok
  end

  def delete(name) do
    write(@profiles_key, Map.delete(read(@profiles_key) || %{}, name))
    invalidate()
    :ok
  end

  def migration, do: read(@migration_key)
  def put_migration(state), do: write(@migration_key, state)

  def invalidate, do: Cache.delete(@cache_key)

  # ---------------------------------------------------------------- internals

  @doc "The profile built from env vars (first-boot default)."
  def env_default do
    provider = Application.get_env(:sos_bharat, :storage_default, [])[:provider] || "local"
    s3 = Application.get_env(:sos_bharat, SosBharat.Media.Storage.S3, [])

    %{
      name: "default",
      provider: provider,
      endpoint: s3[:endpoint],
      region: s3[:region],
      bucket: s3[:bucket],
      prefix: trim_prefix(s3[:prefix]),
      cdn_url: String.trim_trailing(SosBharat.Settings.public(:media_cdn_url) || "", "/"),
      access_key: s3[:access_key],
      secret_key: s3[:secret_key]
    }
  end

  defp encode(p) do
    fields =
      p
      |> Map.take(Enum.map(@fields, &String.to_existing_atom/1))
      |> Map.new(fn {k, v} -> {to_string(k), v} end)

    case p[:secret_key] do
      s when is_binary(s) and s != "" -> Map.put(fields, "secret_key_enc", SecretBox.encrypt(s))
      _ -> fields
    end
  end

  defp decode(name, stored) do
    secret =
      case stored["secret_key_enc"] do
        nil ->
          nil

        enc ->
          case SecretBox.decrypt(enc) do
            {:ok, s} ->
              s

            :error ->
              require Logger

              Logger.error(
                "[storage] can't decrypt the secret of profile #{name}: check SETTINGS_ENCRYPTION_KEY"
              )

              nil
          end
      end

    @fields
    |> Map.new(&{String.to_existing_atom(&1), stored[&1]})
    |> Map.merge(%{name: name, secret_key: secret})
  end

  defp read(key) do
    case Repo.get(SystemConfig, key) do
      %SystemConfig{value: v} -> v
      nil -> nil
    end
  end

  defp write(key, value) do
    {:ok, _} = SosBharat.Settings.put(key, value)
    :ok
  end

  defp trim_prefix(p) when is_binary(p), do: String.trim(p, "/")
  defp trim_prefix(_), do: ""

  defp blank(nil), do: nil

  defp blank(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      t -> t
    end
  end

  defp blank(_), do: :invalid
end
