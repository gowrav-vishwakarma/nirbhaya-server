defmodule SosBharat.Accounts.Referral do
  @moduledoc "Who invited whom. One referral per referred user, ever."
  use SosBharat.Schema

  schema "referrals" do
    belongs_to :referrer, SosBharat.Accounts.User
    belongs_to :referred, SosBharat.Accounts.User
    timestamps(updated_at: false)
  end
end
