defmodule SosBharat.Community.PostReport do
  @moduledoc "A user's report of a post, reviewed by moderators."
  use SosBharat.Schema

  schema "post_reports" do
    belongs_to :post, SosBharat.Community.Post
    belongs_to :reporter, SosBharat.Accounts.User
    field :reason, :string
    field :status, :string, default: "open"
    field :resolution, :string
    field :resolved_by_id, :integer
    field :resolved_at, :utc_datetime_usec
    timestamps()
  end
end
