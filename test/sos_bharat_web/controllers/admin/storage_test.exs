defmodule SosBharatWeb.Admin.StorageTest do
  @moduledoc "Runtime storage: keys-only media, encrypted profiles, test connection, migration."
  use SosBharatWeb.ConnCase, async: false

  import Mox
  import Ecto.Query

  alias SosBharat.{AuditLog, Repo, SecretBox, SystemConfig}
  alias SosBharat.Media.{Missing, Storage, StorageSettings}
  alias SosBharat.Media.Workers.MediaMigrate

  setup :set_mox_global

  setup %{conn: conn} do
    %{conn: conn, ca: admin_auth(conn, admin()), reader: admin_auth(conn, admin(["config.read"]))}
  end

  @s3 %{
    "name" => "spaces",
    "provider" => "s3",
    "endpoint" => "https://blr1.digitaloceanspaces.com",
    "region" => "blr1",
    "bucket" => "sos-media",
    "prefix" => "/public/",
    "cdn_url" => "https://cdn.sosbharat.test/",
    "access_key" => "AKIAEXAMPLE",
    "secret_key" => "SuperSecret-123"
  }

  describe "URLs are built at response time" do
    test "a CDN change applies to stored keys at once; external URLs pass through", %{
      conn: conn,
      ca: ca
    } do
      u = user(name: "Media")
      p = post_row(u, 0.0, %{media_keys: ["posts/1/a.webp"], video_url: "https://youtu.be/x"})

      body = conn |> get(~p"/api/v1/posts/#{p.id}") |> json_response(200)
      old = StorageSettings.current().cdn_url
      assert body["media_urls"] == ["#{old}/posts/1/a.webp"]
      assert body["video_url"] == "https://youtu.be/x"

      ca
      |> put(~p"/api/v1/admin/storage", %{
        name: "default",
        provider: "local",
        cdn_url: "https://cdn2.example.com/"
      })
      |> json_response(200)

      body = conn |> get(~p"/api/v1/posts/#{p.id}") |> json_response(200)
      assert body["media_urls"] == ["https://cdn2.example.com/posts/1/a.webp"]

      config = conn |> get(~p"/api/v1/config") |> json_response(200)
      assert config["media"]["cdn_url"] == "https://cdn2.example.com"
      assert config["media_cdn_url"] == "https://cdn2.example.com"
      assert config["socket_url"] =~ ~r{^wss?://.+/socket/websocket$}
      assert config["admin_socket_url"] =~ ~r{^wss?://.+/admin-socket/websocket$}
      assert config["environment"] == "test"
      assert config["ice"]["credentials_path"] == "/api/v1/calls/ice"

      # A key known to be missing is served as null.
      Missing.mark(["posts/1/a.webp"], "default")
      on_exit(fn -> :ets.delete(:media_missing_keys, "posts/1/a.webp") end)

      assert conn |> get(~p"/api/v1/posts/#{p.id}") |> json_response(200) |> Map.get("media_urls") ==
               [nil]
    end
  end

  describe "profiles and secrets" do
    test "secrets are encrypted at rest and never returned", %{ca: ca, reader: reader} do
      reader |> put(~p"/api/v1/admin/storage", @s3) |> problem(403)
      ca |> put(~p"/api/v1/admin/storage", Map.put(@s3, "provider", "ftp")) |> problem(422)
      ca |> put(~p"/api/v1/admin/storage", Map.delete(@s3, "secret_key")) |> problem(422)

      resp = ca |> put(~p"/api/v1/admin/storage", @s3)
      body = json_response(resp, 200)
      refute resp.resp_body =~ "SuperSecret"
      assert body["active"] == "default"

      spaces = Enum.find(body["profiles"], &(&1["name"] == "spaces"))
      assert spaces["has_secret"] == true
      refute Map.has_key?(spaces, "secret_key")
      assert spaces["prefix"] == "public" and spaces["cdn_url"] == "https://cdn.sosbharat.test"

      stored = Repo.get!(SystemConfig, "storage.profiles").value
      refute inspect(stored) =~ "SuperSecret"
      assert {:ok, "SuperSecret-123"} = SecretBox.decrypt(stored["spaces"]["secret_key_enc"])
      assert StorageSettings.profile("spaces").secret_key == "SuperSecret-123"

      # Omitting the secret keeps it.
      ca
      |> put(~p"/api/v1/admin/storage", Map.merge(@s3, %{"secret_key" => "", "region" => "sgp1"}))
      |> json_response(200)

      assert %{secret_key: "SuperSecret-123", region: "sgp1"} = StorageSettings.profile("spaces")

      reader_body = reader |> get(~p"/api/v1/admin/storage") |> json_response(200)
      refute inspect(reader_body) =~ "SuperSecret"

      audits = Repo.all(from a in AuditLog, where: a.action == "storage.updated")
      assert length(audits) == 2
      refute inspect(audits) =~ "SuperSecret"

      assert SecretBox.decrypt("v1.AAAA") == :error

      # The active profile can't be deleted; others can.
      ca |> delete(~p"/api/v1/admin/storage/profiles/default") |> problem(409)
      assert ca |> delete(~p"/api/v1/admin/storage/profiles/spaces") |> response(204)
      ca |> delete(~p"/api/v1/admin/storage/profiles/spaces") |> problem(404)
    end

    test "activate switches storage at once", %{ca: ca} do
      ca |> put(~p"/api/v1/admin/storage", Map.put(@s3, "activate", true)) |> json_response(200)
      assert StorageSettings.current().name == "spaces"
      assert Storage.url("posts/x.webp") == "https://cdn.sosbharat.test/posts/x.webp"
      assert Storage.key_prefix() == "public/"
    end
  end

  test "without a CDN address files are read from the bucket or this server", %{ca: ca} do
    cdn = fn params ->
      body = ca |> put(~p"/api/v1/admin/storage", params) |> json_response(200)
      Enum.find(body["profiles"], &(&1["name"] == params["name"]))["cdn_url"]
    end

    assert cdn.(Map.put(@s3, "cdn_url", nil)) == "https://blr1.digitaloceanspaces.com/sos-media"
    assert cdn.(%{"name" => "disk", "provider" => "local"}) =~ ~r{^http.+/media$}
  end

  describe "test connection" do
    test "uploads, reads back and deletes a probe", %{ca: ca, reader: reader} do
      expect(SosBharat.StorageMock, :put_object, fn %{
                                                      name: "spaces",
                                                      secret_key: "SuperSecret-123"
                                                    },
                                                    key,
                                                    body,
                                                    "text/plain" ->
        Process.put(:probe, {key, body})
        :ok
      end)

      expect(SosBharat.StorageMock, :get_object, fn _p, key ->
        {^key, body} = Process.get(:probe)
        {:ok, body, "text/plain"}
      end)

      expect(SosBharat.StorageMock, :delete_object, fn _p, "public/_probe/" <> _ -> :ok end)

      assert %{"ok" => true, "steps" => ["upload", "read", "delete"]} =
               ca |> post(~p"/api/v1/admin/storage/test", @s3) |> json_response(200)

      # A test doesn't save anything.
      assert StorageSettings.profile("spaces") == nil

      expect(SosBharat.StorageMock, :put_object, fn _, _, _, _ -> {:error, {:http, 403}} end)

      body =
        ca |> post(~p"/api/v1/admin/storage/test", @s3) |> problem(422, "storage_test_failed")

      assert body["detail"] ==
               "upload failed: access denied, check the keys and their permissions"

      reader |> post(~p"/api/v1/admin/storage/test", @s3) |> problem(403)
      assert [_, _] = Repo.all(from a in AuditLog, where: a.action == "storage.tested")
    end
  end

  describe "media migration" do
    setup %{ca: ca} do
      ca |> put(~p"/api/v1/admin/storage", @s3) |> json_response(200)
      u = user(name: "Media", avatar_key: "avatar/1/a.webp")

      post_row(u, 0.0, %{
        media_keys: ["posts/1/p.webp", "posts/1/gone.webp"],
        video_url: "https://youtu.be/x"
      })

      on_exit(fn -> :ets.delete(:media_missing_keys, "posts/1/gone.webp") end)
      :ok
    end

    test "copies every referenced key, records missing ones, then switches", %{ca: ca} do
      parent = self()

      stub(SosBharat.StorageMock, :get_object, fn %{name: "default"}, key ->
        if key == "posts/1/gone.webp",
          do: {:error, :not_found},
          else: {:ok, "b:" <> key, "image/webp"}
      end)

      stub(SosBharat.StorageMock, :put_object, fn %{name: "spaces"},
                                                  key,
                                                  "b:" <> key,
                                                  "image/webp" ->
        send(parent, {:copied, key})
        :ok
      end)

      assert %{"migration" => %{"status" => "running", "to" => "spaces"}} =
               ca
               |> post(~p"/api/v1/admin/storage/migrate", %{to: "spaces"})
               |> json_response(202)

      ca |> post(~p"/api/v1/admin/storage/migrate", %{to: "spaces"}) |> problem(409)

      assert_enqueued(worker: MediaMigrate, args: %{"to" => "spaces"})
      assert :ok = perform_job(MediaMigrate, %{"to" => "spaces"})

      assert_received {:copied, "avatar/1/a.webp"}
      assert_received {:copied, "posts/1/p.webp"}
      refute_received {:copied, "https://youtu.be/x"}

      %{"migration" => m} = ca |> get(~p"/api/v1/admin/storage/migrate") |> json_response(200)
      assert %{"status" => "done", "total" => 3, "copied" => 2, "missing" => 1, "failed" => 0} = m

      assert StorageSettings.current().name == "spaces"
      assert Storage.url("posts/1/gone.webp") == nil
      assert Storage.url("posts/1/p.webp") == "https://cdn.sosbharat.test/posts/1/p.webp"
      assert Repo.exists?(from a in AuditLog, where: a.action == "storage.switched")

      ca |> post(~p"/api/v1/admin/storage/migrate", %{to: "spaces"}) |> problem(422)
      ca |> post(~p"/api/v1/admin/storage/migrate", %{to: "nope"}) |> problem(422)
    end

    test "photos posted while copying are copied too", %{ca: ca} do
      parent = self()
      late = user(name: "Late")

      stub(SosBharat.StorageMock, :get_object, fn _, key ->
        if key == "avatar/1/a.webp" do
          Repo.update!(Ecto.Changeset.change(late, avatar_key: "avatar/2/late.webp"))
        end

        {:ok, "x", "image/webp"}
      end)

      stub(SosBharat.StorageMock, :put_object, fn _, key, _, _ ->
        send(parent, {:copied, key})
        :ok
      end)

      ca |> post(~p"/api/v1/admin/storage/migrate", %{to: "spaces"}) |> json_response(202)
      assert :ok = perform_job(MediaMigrate, %{"to" => "spaces"})
      assert_received {:copied, "avatar/2/late.webp"}
      assert %{"status" => "done", "total" => 4, "copied" => 4} = StorageSettings.migration()
    end

    test "a migration cut off by a restart doesn't block a new one", %{ca: ca} do
      old = DateTime.add(DateTime.utc_now(), -3600)
      StorageSettings.put_migration(%{"status" => "running", "updated_at" => old})
      ca |> post(~p"/api/v1/admin/storage/migrate", %{to: "spaces"}) |> json_response(202)
    end

    test "a failed copy doesn't switch", %{ca: ca} do
      stub(SosBharat.StorageMock, :put_object, fn _, _, _, _ -> {:error, :timeout} end)
      ca |> post(~p"/api/v1/admin/storage/migrate", %{to: "spaces"}) |> json_response(202)
      assert :ok = perform_job(MediaMigrate, %{"to" => "spaces"})

      assert %{"status" => "failed", "failed" => 3} = StorageSettings.migration()
      assert StorageSettings.current().name == "default"
    end
  end
end
