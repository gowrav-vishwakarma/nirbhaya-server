defmodule SosBharatWeb.Admin.StorageController do
  @moduledoc """
  Admin: runtime storage profiles (System → Storage). Reading needs `config.read`; changing,
  testing and migrating need `config.write`. Secrets are write-only: responses carry
  `has_secret` instead. Every change is audit-logged.
  """
  use SosBharatWeb, :controller
  alias SosBharat.AuditLog
  alias SosBharat.Media.{Migration, Storage, StorageSettings}
  alias SosBharat.Media.Workers.MediaMigrate

  defp permit(conn, perm), do: Policy.authorize(:admin, admin(conn), perm)

  defp audit(conn, action, meta),
    do: AuditLog.record({:admin, admin(conn).id}, action, nil, meta, ip(conn))

  def show(conn, _) do
    with :ok <- permit(conn, "config.read"), do: json(conn, state())
  end

  # PUT /admin/storage {name, provider, endpoint, region, bucket, prefix, cdn_url, access_key,
  # secret_key?, activate?}: creates or updates one profile; `activate` switches to it at once
  # (use migrate to copy existing media first).
  def update(conn, params) do
    name = params["name"] || "default"
    activate? = params["activate"] in [true, "true"]

    with :ok <- permit(conn, "config.write"),
         {:ok, profile} <- StorageSettings.build(name, params),
         :ok <- StorageSettings.save(profile, activate: activate?) do
      audit(conn, "storage.updated", %{
        name: name,
        fields:
          params
          |> Map.keys()
          |> Enum.filter(
            &(&1 in ~w(provider endpoint region bucket prefix cdn_url access_key secret_key))
          ),
        activated: activate?
      })

      json(conn, state())
    end
  end

  def delete(conn, %{"name" => name}) do
    with :ok <- permit(conn, "config.write") do
      cond do
        name == StorageSettings.active_name() ->
          {:error, {:conflict, "profile_active", "Switch to another profile first."}}

        name not in Map.keys(StorageSettings.profiles()) ->
          {:error, :not_found}

        true ->
          :ok = StorageSettings.delete(name)
          audit(conn, "storage.deleted", %{name: name})
          no_content(conn)
      end
    end
  end

  # POST /admin/storage/test: the same fields as PUT (unsaved; a missing secret uses the stored
  # one). Uploads, reads back and deletes a small probe object.
  def test(conn, params) do
    with :ok <- permit(conn, "config.write"),
         {:ok, profile} <- StorageSettings.build(params["name"] || "default", params) do
      result = probe(profile)

      audit(conn, "storage.tested", %{
        name: profile.name,
        ok: result.ok,
        step: result[:failed_step]
      })

      if result.ok,
        do: json(conn, result),
        else:
          {:error,
           {:unprocessable, "storage_test_failed",
            "#{result.failed_step} failed: #{result.detail}"}}
    end
  end

  def migrate(conn, %{"to" => to}) do
    with :ok <- permit(conn, "config.write"),
         {:ok, from, to_profile} <- Migration.check(to) do
      state = Migration.queue(from, to_profile, {:admin, admin(conn).id})
      {:ok, _} = Oban.insert(MediaMigrate.new(%{"to" => to, "admin_id" => admin(conn).id}))
      conn |> put_status(202) |> json(%{migration: state})
    end
  end

  def migrate(_conn, _), do: {:error, {:validation, %{to: ["can't be blank"]}}}

  def migration(conn, _) do
    with :ok <- permit(conn, "config.read"),
         do: json(conn, %{migration: StorageSettings.migration()})
  end

  defp state do
    %{
      active: StorageSettings.active_name(),
      profiles:
        StorageSettings.profiles()
        |> Map.values()
        |> Enum.sort_by(& &1.name)
        |> Enum.map(&StorageSettings.public/1),
      migration: StorageSettings.migration()
    }
  end

  defp probe(profile) do
    impl = Storage.impl_for(profile)

    key =
      "#{if profile[:prefix] in [nil, ""], do: "", else: profile.prefix <> "/"}_probe/#{Ecto.UUID.generate()}.txt"

    body = "sosbharat storage probe " <> Base.encode16(:crypto.strong_rand_bytes(8))

    with {:upload, :ok} <- {:upload, impl.put_object(profile, key, body, "text/plain")},
         {:read, {:ok, ^body, _ct}} <- {:read, impl.get_object(profile, key)},
         {:delete, :ok} <- {:delete, impl.delete_object(profile, key)} do
      %{ok: true, steps: ["upload", "read", "delete"]}
    else
      {step, error} -> %{ok: false, failed_step: to_string(step), detail: explain(error)}
    end
  end

  defp explain({:ok, _other, _}), do: "the file came back different"
  defp explain({:error, {:http, 403}}), do: "access denied, check the keys and their permissions"
  defp explain({:error, {:http, 404}}), do: "the bucket was not found"
  defp explain({:error, {:http, s}}), do: "the storage answered #{s}"
  defp explain({:error, :not_found}), do: "the file was not there, or may not be read"
  defp explain({:error, %{reason: r}}), do: "the storage can't be reached (#{inspect(r)})"
  defp explain({:error, reason}), do: inspect(reason)
end
