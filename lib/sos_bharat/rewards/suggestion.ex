defmodule SosBharat.Rewards.Suggestion do
  @moduledoc "A user's suggestion (max 5 per user)."
  use SosBharat.Schema

  schema "suggestions" do
    belongs_to :user, SosBharat.Accounts.User
    field :topic, :string
    field :body, :string
    timestamps()
  end

  def changeset(s, attrs) do
    s
    |> cast(attrs, [:topic, :body])
    |> validate_required([:topic, :body])
    |> validate_inclusion(:topic, ~w(app_feature safety_tip community_improvement other))
    |> validate_length(:body, min: 3, max: 2000)
  end
end
