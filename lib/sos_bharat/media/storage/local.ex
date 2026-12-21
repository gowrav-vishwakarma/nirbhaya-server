defmodule SosBharat.Media.Storage.Local do
  @moduledoc """
  Local-disk storage for development. Presigned URLs point at this server
  (`PUT /media-upload/<key>?...`, HMAC-signed with content type, size and expiry); files are
  served from `GET /media/<key>` (or nginx). Env: LOCAL_UPLOAD_DIR, PUBLIC_URL. Public URLs use
  the storage profile's `cdn_url` (default `PUBLIC_URL/media`).
  """
  @behaviour SosBharat.Media.Storage

  @expires_s 900

  defp config, do: Application.fetch_env!(:sos_bharat, __MODULE__)
  def dir, do: config()[:dir]

  @impl true
  def presign_put(key, content_type, size) do
    exp = System.system_time(:second) + @expires_s
    sig = sign(key, content_type, size, exp)
    query = URI.encode_query(%{"ct" => content_type, "size" => size, "exp" => exp, "sig" => sig})

    {:ok,
     %{
       url: "#{config()[:base_url]}/media-upload/#{key}?#{query}",
       method: "PUT",
       headers: %{"content-type" => content_type},
       expires_at: DateTime.from_unix!(exp)
     }}
  end

  @doc "Checks a local upload signature. Used by the upload controller."
  def verify(key, content_type, size, exp, sig) do
    with {size, ""} <- Integer.parse(to_string(size)),
         {exp, ""} <- Integer.parse(to_string(exp)),
         true <- exp > System.system_time(:second),
         true <- Plug.Crypto.secure_compare(sign(key, content_type, size, exp), to_string(sig)) do
      {:ok, size}
    else
      _ -> :error
    end
  end

  defp sign(key, ct, size, exp) do
    secret = Application.fetch_env!(:sos_bharat, :auth)[:upload_secret]

    :crypto.mac(:hmac, :sha256, secret, "local-upload|#{key}|#{ct}|#{size}|#{exp}")
    |> Base.url_encode64(padding: false)
  end

  @doc "Absolute path for a key, refusing anything that escapes the upload dir."
  def path(key) do
    root = Path.expand(dir())
    full = Path.expand(Path.join(root, key))
    if String.starts_with?(full, root <> "/"), do: {:ok, full}, else: :error
  end

  @impl true
  def presign_get(key), do: public_url(key)

  @impl true
  def exists?(key) do
    case path(key) do
      {:ok, p} -> File.regular?(p)
      :error -> false
    end
  end

  @impl true
  # sobelow_skip ["Traversal.FileModule"]
  def delete(key) do
    with {:ok, p} <- path(key) do
      _ = File.rm(p)
      :ok
    end
  end

  @impl true
  def public_url(key), do: "#{SosBharat.Media.StorageSettings.current().cdn_url}/#{key}"

  # The profile is ignored: local storage is this server's upload directory.
  @impl true
  # sobelow_skip ["Traversal.FileModule"]
  def get_object(_profile, key) do
    with {:ok, p} <- path(key),
         {:ok, body} <- File.read(p) do
      {:ok, body, MIME.from_path(p)}
    else
      {:error, :enoent} -> {:error, :not_found}
      :error -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  # sobelow_skip ["Traversal.FileModule"]
  def put_object(_profile, key, body, _content_type) do
    with {:ok, p} <- path(key),
         :ok <- File.mkdir_p(Path.dirname(p)) do
      File.write(p, body)
    else
      :error -> {:error, :invalid_key}
      error -> error
    end
  end

  @impl true
  def delete_object(_profile, key), do: delete(key)
end
