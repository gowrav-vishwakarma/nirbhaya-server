defmodule SosBharat.Sms.Log do
  @moduledoc """
  Development SMS provider: logs the OTP instead of sending it. The code itself is only
  written when `config :sos_bharat, :log_otps, true` (set in dev.exs); the phone is masked.

  Builds with dev routes (dev, and the e2e image) also keep the last code per phone for 10
  minutes so tests can read it from `GET /api/v1/dev/otp/:phone`.
  """
  @behaviour SosBharat.Sms.SmsProvider
  require Logger

  @keep? Application.compile_env(:sos_bharat, :dev_routes, false)
  @ttl_ms :timer.minutes(10)

  @impl true
  def send_otp(phone, code) do
    shown = if Application.get_env(:sos_bharat, :log_otps, false), do: code, else: "******"
    Logger.info("[sms] OTP for #{SosBharat.Phone.mask(phone)}: #{shown}")
    if @keep?, do: remember(phone, code)
    :ok
  end

  defp remember(phone, code) do
    expires = System.monotonic_time(:millisecond) + @ttl_ms

    :ets.insert(
      SosBharat.Cache,
      {{:dev_otp, phone}, %{code: code, at: DateTime.utc_now()}, expires}
    )
  end

  @doc "The last OTP sent to `phone` (E.164) in the last 10 minutes, or nil. Dev builds only."
  def last_otp(phone) do
    now = System.monotonic_time(:millisecond)

    case :ets.lookup(SosBharat.Cache, {:dev_otp, phone}) do
      [{_, value, expires}] when expires > now -> value
      _ -> nil
    end
  end
end
