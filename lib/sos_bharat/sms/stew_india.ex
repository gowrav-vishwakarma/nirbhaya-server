defmodule SosBharat.Sms.StewIndia do
  @moduledoc """
  The existing STEW India SMS gateway (legacy-inventory §4.1, §6), DLT template
  `SMS_TEMPLATE_ID`, route TRANS.

  Transport: the gateway's HTTPS endpoint currently serves an incomplete certificate chain
  (verification fails), so the default `SMS_BASE_URL` is the plain-HTTP URL v2 uses. Switch
  `SMS_BASE_URL` to `https://...` as soon as the provider fixes its certificate.
  """
  @behaviour SosBharat.Sms.SmsProvider
  require Logger
  alias SosBharat.Sms.SmsProvider

  @impl true
  def send_otp(phone, code) do
    config = Application.fetch_env!(:sos_bharat, __MODULE__)

    params = [
      username: config[:user],
      apikey: config[:api_key],
      apirequest: "Text",
      sender: config[:sender_id],
      mobile: SosBharat.Phone.national(phone),
      message: SmsProvider.otp_text(code),
      route: "TRANS",
      TemplateID: config[:template_id],
      format: "JSON"
    ]

    case Req.get(config[:base_url], params: params, retry: false, receive_timeout: 10_000) do
      {:ok, %Req.Response{status: 200, body: body}} ->
        if failed?(body) do
          Logger.error("[sms] gateway rejected message: #{inspect(redact(body))}")
          {:error, :gateway_rejected}
        else
          :ok
        end

      {:ok, %Req.Response{status: status}} ->
        Logger.error("[sms] gateway HTTP #{status}")
        {:error, {:http, status}}

      {:error, reason} ->
        Logger.error("[sms] gateway unreachable: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp failed?(%{"status" => status}) when is_binary(status),
    do: String.downcase(status) in ["error", "failed", "failure"]

  defp failed?(_), do: false

  defp redact(body), do: Map.drop(body, ["apikey", "message"])
end
