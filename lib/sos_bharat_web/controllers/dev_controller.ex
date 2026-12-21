defmodule SosBharatWeb.DevController do
  @moduledoc """
  Test helpers, compiled only into dev and e2e builds (`dev_routes`), and refused at runtime when
  APP_ENV is production. Needs SMS_PROVIDER=log.
  """
  use SosBharatWeb, :controller

  def otp(conn, %{"phone" => raw}) do
    with :ok <- allowed(),
         {:ok, phone} <- SosBharat.Phone.normalize(raw) |> ok_or_validation(),
         %{} = otp <- SosBharat.Sms.Log.last_otp(phone) || {:error, :not_found} do
      json(conn, %{phone: phone, code: otp.code, sent_at: otp.at})
    end
  end

  defp allowed do
    if SosBharat.Settings.public(:environment) == "production",
      do: {:error, :not_found},
      else: :ok
  end

  defp ok_or_validation({:ok, p}), do: {:ok, p}

  defp ok_or_validation(:error),
    do: {:error, {:validation, %{phone: ["is not a valid phone number"]}}}
end
