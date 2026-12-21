defmodule SosBharat.Media.Storage.S3 do
  @moduledoc """
  S3-compatible storage with SigV4 presigned PUT URLs (Req's built-in signer, path-style).
  The content type and exact content length are part of the signature, so the client cannot
  upload a different type or size than it declared. Endpoint, region, bucket and credentials
  come from the storage profile (`SosBharat.Media.StorageSettings`), read at call time.
  """
  @behaviour SosBharat.Media.Storage
  alias SosBharat.Media.StorageSettings

  @expires_s 900

  defp object_url(p, key), do: "#{String.trim_trailing(p.endpoint, "/")}/#{p.bucket}/#{key}"

  defp creds(p),
    do: [
      access_key_id: p.access_key,
      secret_access_key: p.secret_key,
      region: p.region,
      service: :s3
    ]

  @impl true
  def presign_put(key, content_type, size) do
    p = StorageSettings.current()
    now = DateTime.utc_now()
    headers = [{"content-type", content_type}, {"content-length", Integer.to_string(size)}]

    url =
      Req.Utils.aws_sigv4_url(
        creds(p) ++
          [
            datetime: now,
            method: :put,
            url: object_url(p, key),
            expires: @expires_s,
            headers: headers
          ]
      )

    {:ok,
     %{
       url: to_string(url),
       method: "PUT",
       headers: Map.new(headers),
       expires_at: DateTime.add(now, @expires_s)
     }}
  end

  @impl true
  def presign_get(key) do
    p = StorageSettings.current()

    Req.Utils.aws_sigv4_url(
      creds(p) ++
        [datetime: DateTime.utc_now(), method: :get, url: object_url(p, key), expires: 300]
    )
    |> to_string()
  end

  @impl true
  def exists?(key) do
    p = StorageSettings.current()

    case Req.head(object_url(p, key), aws_sigv4: creds(p), retry: false) do
      {:ok, %Req.Response{status: 200}} -> true
      _ -> false
    end
  end

  @impl true
  def delete(key), do: delete_object(StorageSettings.current(), key)

  @impl true
  def public_url(key), do: "#{StorageSettings.current().cdn_url}/#{key}"

  @impl true
  def get_object(p, key) do
    case Req.get(object_url(p, key), aws_sigv4: creds(p), retry: false, decode_body: false) do
      {:ok, %Req.Response{status: 200, body: body} = r} ->
        ct = r |> Req.Response.get_header("content-type") |> List.first()
        {:ok, body, ct || "application/octet-stream"}

      {:ok, %Req.Response{status: s}} when s in [403, 404] ->
        {:error, :not_found}

      {:ok, %Req.Response{status: s}} ->
        {:error, {:http, s}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def put_object(p, key, body, content_type) do
    case Req.put(object_url(p, key),
           body: body,
           headers: [{"content-type", content_type}],
           aws_sigv4: creds(p),
           retry: false
         ) do
      {:ok, %Req.Response{status: s}} when s in 200..299 -> :ok
      {:ok, %Req.Response{status: s}} -> {:error, {:http, s}}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def delete_object(p, key) do
    case Req.delete(object_url(p, key), aws_sigv4: creds(p), retry: false) do
      {:ok, %Req.Response{status: s}} when s in [200, 204, 404] -> :ok
      {:ok, %Req.Response{status: s}} -> {:error, {:http, s}}
      {:error, reason} -> {:error, reason}
    end
  end
end
