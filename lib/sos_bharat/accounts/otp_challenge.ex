defmodule SosBharat.Accounts.OtpChallenge do
  @moduledoc "One OTP sent to a phone. Only the HMAC of the code is stored."
  use SosBharat.Schema

  schema "otp_challenges" do
    field :phone, :string
    field :code_hash, :binary
    field :expires_at, :utc_datetime_usec
    field :attempts, :integer, default: 0
    field :consumed_at, :utc_datetime_usec
    field :ip, :string
    timestamps(updated_at: false)
  end
end
