defmodule SosBharat.SecretBox do
  @moduledoc """
  AES-256-GCM for secrets kept in the database (storage credentials in system_config). The key
  is env `SETTINGS_ENCRYPTION_KEY` (32+ random bytes, required in production). Ciphertexts are
  `"v1." <> base64url(iv <> tag <> ciphertext)`, so a rotated or wrong key fails loudly instead of
  returning garbage.
  """

  @aad "sosbharat-settings"

  def encrypt(plain) when is_binary(plain) do
    iv = :crypto.strong_rand_bytes(12)
    {ct, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, plain, @aad, true)
    "v1." <> Base.url_encode64(iv <> tag <> ct, padding: false)
  end

  def decrypt("v1." <> data) do
    with {:ok, <<iv::binary-12, tag::binary-16, ct::binary>>} <-
           Base.url_decode64(data, padding: false),
         plain when is_binary(plain) <-
           :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, ct, @aad, tag, false) do
      {:ok, plain}
    else
      _ -> :error
    end
  end

  def decrypt(_), do: :error

  defp key do
    secret = Application.fetch_env!(:sos_bharat, :auth)[:settings_key]
    :crypto.hash(:sha256, secret)
  end
end
