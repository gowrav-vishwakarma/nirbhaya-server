defmodule SosBharat.Media.Storage do
  @moduledoc """
  Object storage behind a behaviour. `S3` (any S3 API: DigitalOcean Spaces, SeaweedFS, MinIO, R2)
  or `Local` (disk, served under /media). Which one, and its credentials and CDN, come from the
  active runtime profile (`SosBharat.Media.StorageSettings`), read at call time.

  The app uploads directly with a presigned PUT; the server never streams file bytes, except the
  Local implementation (which plays the role of the bucket), the admin connection test and the
  media migration (`*_object` callbacks, which take an explicit profile).

  Only keys are stored in the database. `url/1` builds the public URL from the current profile's
  CDN base at response time, so a new CDN applies to every app at once.
  """
  alias SosBharat.Media.{Missing, StorageSettings}

  @type presigned :: %{
          url: String.t(),
          method: String.t(),
          headers: map(),
          expires_at: DateTime.t()
        }
  @type profile :: map()

  @callback presign_put(key :: String.t(), content_type :: String.t(), size :: pos_integer()) ::
              {:ok, presigned()} | {:error, term()}
  @callback exists?(key :: String.t()) :: boolean()
  @callback delete(key :: String.t()) :: :ok | {:error, term()}
  @callback public_url(key :: String.t()) :: String.t()
  @doc "Short-lived URL to read a private object (SOS recordings)."
  @callback presign_get(key :: String.t()) :: String.t()

  @doc "Reads an object from `profile`: `{:ok, bytes, content_type}` or `{:error, :not_found | term}`."
  @callback get_object(profile(), key :: String.t()) ::
              {:ok, binary(), String.t()} | {:error, term()}
  @callback put_object(profile(), key :: String.t(), binary(), content_type :: String.t()) ::
              :ok | {:error, term()}
  @callback delete_object(profile(), key :: String.t()) :: :ok | {:error, term()}

  @doc "The implementation for the active profile (tests set a mock with `config :storage`)."
  def impl, do: impl_for(StorageSettings.current())

  def impl_for(%{provider: provider}) do
    case Application.get_env(:sos_bharat, :storage) do
      nil -> module(provider)
      override -> override
    end
  end

  defp module("s3"), do: SosBharat.Media.Storage.S3
  defp module(_), do: SosBharat.Media.Storage.Local

  @doc """
  Public URL for a stored key: the active profile's CDN base + key. An absolute value (an
  external link such as YouTube, or a v2 URL on a host we don't own) is returned as is. A key
  known to be missing from storage (see `SosBharat.Media.Missing`) gives nil, so apps show a
  placeholder instead of a broken image.
  """
  def url(nil), do: nil
  def url(""), do: nil
  def url("http://" <> _ = absolute), do: absolute
  def url("https://" <> _ = absolute), do: absolute

  def url(key) do
    if Missing.missing?(key),
      do: nil,
      else: "#{StorageSettings.current().cdn_url}/#{key}"
  end

  @doc "The key prefix for new uploads (the active profile's folder, v2's S3_PUBLIC_FOLDER)."
  def key_prefix do
    case StorageSettings.current().prefix do
      p when p in [nil, ""] -> ""
      p -> p <> "/"
    end
  end
end
