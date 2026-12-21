defmodule SosBharat.Care.CheckinSuggestion do
  @moduledoc """
  A trusted contact (one with `can_raise_sos`) suggests a check-in schedule to the person. It
  applies only when that person accepts (§9.4).
  """
  use SosBharat.Schema

  schema "checkin_suggestions" do
    belongs_to :from_user, SosBharat.Accounts.User
    belongs_to :to_user, SosBharat.Accounts.User
    field :window_start, :time
    field :deadline, :time
    field :days, {:array, :integer}, default: [1, 2, 3, 4, 5, 6, 7]
    field :status, :string, default: "pending"
    field :decided_at, :utc_datetime_usec
    timestamps()
  end

  def changeset(s, attrs) do
    s
    |> cast(attrs, [:window_start, :deadline, :days])
    |> validate_required([:window_start, :deadline])
    |> SosBharat.Care.CheckinSchedule.validate_window()
    |> validate_change(:days, fn :days, days ->
      if days != [] and Enum.all?(days, &(&1 in 1..7)), do: [], else: [days: "is invalid"]
    end)
    |> unique_constraint([:from_user_id, :to_user_id],
      name: :checkin_suggestions_one_pending_index,
      message: "you already have a suggestion waiting"
    )
  end
end
