defmodule SosBharat.Sms.SmsProvider do
  @moduledoc """
  Sends OTP SMS. Implementations: `SosBharat.Sms.StewIndia` (the existing gateway) and
  `SosBharat.Sms.Log` (dev/test: logs the code). Selected with `SMS_PROVIDER`.
  """

  @callback send_otp(phone :: String.t(), code :: String.t()) :: :ok | {:error, term()}

  def impl, do: Application.fetch_env!(:sos_bharat, :sms_provider)

  @doc "The DLT-registered OTP text (template 1407173149479902847). Must not change without re-registering."
  def otp_text(code),
    do:
      "Welcome to SOSBharat! #{code} is your OTP to join our safety-first community. " <>
        "Together we're stronger! By- Xavoc Technocrats Pvt. Ltd."
end
