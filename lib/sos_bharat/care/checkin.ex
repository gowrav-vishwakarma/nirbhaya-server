defmodule SosBharat.Care.Checkin do
  @moduledoc "One check-in day (IST) for a user: pending → ok, or missed after the deadline."
  use SosBharat.Schema

  schema "checkins" do
    belongs_to :user, SosBharat.Accounts.User
    field :day, :date
    field :status, :string, default: "pending"
    field :ok_at, :utc_datetime_usec
    field :alerted_at, :utc_datetime_usec
    timestamps()
  end
end
