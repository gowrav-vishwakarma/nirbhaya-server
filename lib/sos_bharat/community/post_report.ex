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
    # A community moderator's decision (docs/moderation.md); staff use resolved_by_id.
    field :resolved_by_user_id, :integer
    field :escalated_at, :utc_datetime_usec
    field :escalated_by_user_id, :integer
    timestamps()
  end
end
