defmodule SosBharat.Moderation.Nomination do
  @moduledoc """
  A community moderator found eligible for a higher rank (district_2 or state) by the daily
  promotion job. An admin approves or declines it (docs/moderation.md §4).
  """
  use SosBharat.Schema

  schema "moderator_nominations" do
    belongs_to :user, SosBharat.Accounts.User
    field :rank, :string
    field :state, :string
    field :district_code, :integer
    field :points, :integer, default: 0
    field :status, :string, default: "pending"
    field :note, :string
    belongs_to :decided_by_admin, SosBharat.Admin.AdminUser
    field :decided_at, :utc_datetime_usec
    timestamps()
  end
end
