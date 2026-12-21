defmodule SosBharat.Rewards.PointRule do
  @moduledoc "Points awarded for an action, with a frequency cap."
  use SosBharat.Schema

  schema "point_rules" do
    field :action, :string
    field :points, :integer, default: 0
    field :frequency, :string, default: "once"
    field :active, :boolean, default: true
    field :conditions, :map, default: %{}
    timestamps()
  end

  def changeset(rule, attrs) do
    rule
    |> cast(attrs, [:action, :points, :frequency, :active, :conditions])
    |> validate_required([:action, :points, :frequency])
    |> validate_format(:action, ~r/^[a-z_]{2,50}$/)
    |> validate_number(:points, greater_than_or_equal_to: -1000, less_than_or_equal_to: 10_000)
    |> validate_inclusion(:frequency, ~w(once daily weekly monthly always))
    |> unique_constraint(:action)
  end
end
