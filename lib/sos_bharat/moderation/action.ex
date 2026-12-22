defmodule SosBharat.Moderation.Action do
  @moduledoc """
  One community moderator action (docs/moderation.md §5). Feeds undo, the reversal rate, caps
  and the admin's view of a moderator. `state` / `district_code` are the target's place, so
  higher ranks can find actions in their range.
  """
  use SosBharat.Schema

  schema "moderation_actions" do
    belongs_to :grant, SosBharat.Moderation.Grant
    belongs_to :user, SosBharat.Accounts.User
    field :rank, :string
    field :action, :string
    field :target_type, :string
    field :target_id, :integer
    field :state, :string
    field :district_code, :integer
    field :reason, :string
    field :meta, :map, default: %{}
    belongs_to :reversed_by_user, SosBharat.Accounts.User
    belongs_to :reversed_by_admin, SosBharat.Admin.AdminUser
    field :reversed_at, :utc_datetime_usec
    field :reverse_reason, :string
    timestamps(updated_at: false)
  end
end
