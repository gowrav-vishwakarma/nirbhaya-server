defmodule SosBharat.Rewards.PointEvent do
  @moduledoc """
  One award of points. `period` is the frequency bucket (`once`, `2026-12-21`, `2026-W51`,
  `2026-12`, or `ref:<type>:<id>` for per-object awards); a unique partial index on
  `(user_id, action, period)` makes the frequency cap race-free.
  """
  use SosBharat.Schema

  schema "point_events" do
    belongs_to :user, SosBharat.Accounts.User
    field :action, :string
    field :points, :integer
    field :ref_type, :string
    field :ref_id, :integer
    field :day, :date
    field :period, :string
    timestamps(updated_at: false)
  end
end
